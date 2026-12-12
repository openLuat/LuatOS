#ifndef LUAT_PC_PCAP_WRITER_H
#define LUAT_PC_PCAP_WRITER_H

#include <stdint.h>
#include <stdio.h>

#define LUAT_PC_PCAP_FILE_LIMIT (200ULL * 1024 * 1024)

typedef struct {
    FILE *file;
    uint64_t size, limit, session_ms;
    unsigned index;
    char directory[768];
    char path[1024];
} luat_pc_pcap_writer_t;

/* The caller creates directory. Files are opened exclusively, never overwritten. */
int luat_pc_pcap_writer_init(luat_pc_pcap_writer_t *writer, const char *directory,
                             uint64_t session_ms, uint64_t limit);
int luat_pc_pcap_writer_packet(luat_pc_pcap_writer_t *writer, uint64_t epoch_ms,
                               const uint8_t *data, uint16_t captured, uint16_t original);
int luat_pc_pcap_writer_flush(luat_pc_pcap_writer_t *writer);
int luat_pc_pcap_writer_close(luat_pc_pcap_writer_t *writer);

#endif
