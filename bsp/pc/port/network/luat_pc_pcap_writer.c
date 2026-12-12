#include "luat_pc_pcap_writer.h"
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>

#ifdef _WIN32
#include <io.h>
#include <process.h>
#define pc_open _open
#define pc_fdopen _fdopen
#define pc_close _close
#define pc_fileno _fileno
#define pc_getpid _getpid
#else
#include <unistd.h>
#define pc_open open
#define pc_fdopen fdopen
#define pc_close close
#define pc_fileno fileno
#define pc_getpid getpid
#define O_BINARY 0
#endif

static void put32(uint8_t *p, uint32_t n) {
    for (unsigned i = 0; i < 4; ++i) p[i] = (uint8_t)(n >> (8 * i));
}

int luat_pc_pcap_writer_close(luat_pc_pcap_writer_t *w) {
    int ret = w->file ? fclose(w->file) : 0;
    w->file = NULL;
    return ret ? -1 : 0;
}

int luat_pc_pcap_writer_init(luat_pc_pcap_writer_t *w, const char *directory,
                             uint64_t session_ms, uint64_t limit) {
    if (!directory || strlen(directory) >= sizeof(w->directory) || limit < 24 + 16 + 1500) return -1;
    memset(w, 0, sizeof(*w));
    strcpy(w->directory, directory);
    w->session_ms = session_ms;
    w->limit = limit;
    return 0;
}

static int discard_new_file(luat_pc_pcap_writer_t *w) {
    luat_pc_pcap_writer_close(w);
    if (remove(w->path)) fprintf(stderr, "pcap: failed to remove incomplete header: %s\n", w->path);
    return -1;
}

static int open_next(luat_pc_pcap_writer_t *w) {
    if (luat_pc_pcap_writer_close(w)) return -1;
    for (unsigned attempt = 0; attempt < 10000; ++attempt) {
        int n = snprintf(w->path, sizeof(w->path), "%s/luatos_pc_ip_%llu_%u_%04u.pcap",
                         w->directory, (unsigned long long)w->session_ms,
                         (unsigned)pc_getpid(), w->index++);
        if (n < 0 || (size_t)n >= sizeof(w->path)) return -1;
        int fd = pc_open(w->path, O_WRONLY | O_CREAT | O_EXCL | O_BINARY, S_IREAD | S_IWRITE);
        if (fd < 0) {
            if (errno == EEXIST) continue;
            return -1;
        }
        w->file = pc_fdopen(fd, "wb");
        if (!w->file) { pc_close(fd); return discard_new_file(w); }
        /* Surface write failures at the record boundary and keep live captures visible. */
        if (setvbuf(w->file, NULL, _IONBF, 0)) {
            return discard_new_file(w);
        }
        uint8_t header[24] = {0xd4, 0xc3, 0xb2, 0xa1, 2, 0, 4, 0};
        put32(header + 16, 1500);
        put32(header + 20, 101); /* LINKTYPE_RAW: IPv4/IPv6 without Ethernet header. */
        if (fwrite(header, 1, sizeof(header), w->file) != sizeof(header)) {
            return discard_new_file(w);
        }
        w->size = sizeof(header);
        return 0;
    }
    return -1;
}

int luat_pc_pcap_writer_packet(luat_pc_pcap_writer_t *w, uint64_t epoch_ms,
                               const uint8_t *data, uint16_t captured, uint16_t original) {
    if (!data || !captured || captured > 1500 || captured > original) return -1;
    if (!w->file || w->size + 16 + captured > w->limit) {
        if (open_next(w)) return -1;
    }
    uint8_t record[16 + 1500];
    put32(record, (uint32_t)(epoch_ms / 1000));
    put32(record + 4, (uint32_t)(epoch_ms % 1000) * 1000);
    put32(record + 8, captured);
    put32(record + 12, original);
    memcpy(record + 16, data, captured);
    size_t length = 16 + captured;
    if (fwrite(record, 1, length, w->file) != length) {
        /* Preserve complete preceding records if a write fails part way through. */
        fflush(w->file);
#ifdef _WIN32
        int truncated = _chsize_s(pc_fileno(w->file), w->size) == 0;
#else
        int truncated = ftruncate(pc_fileno(w->file), (off_t)w->size) == 0;
#endif
        luat_pc_pcap_writer_close(w);
        if (!truncated) fprintf(stderr, "pcap: failed to remove partial record: %s\n", w->path);
        return -1;
    }
    w->size += length;
    return 0;
}

int luat_pc_pcap_writer_flush(luat_pc_pcap_writer_t *w) {
    return w->file && fflush(w->file) ? -1 : 0;
}
