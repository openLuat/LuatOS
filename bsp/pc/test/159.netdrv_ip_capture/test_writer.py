"""Compile the real PCAP writer and check boundaries, collisions and file format."""
from pathlib import Path
import struct
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
PORT = HERE.parents[1] / "port/network"
SOURCE = r'''
#include "luat_pc_pcap_writer.h"
#include <assert.h>
#include <string.h>
int main(int argc, char **argv) {
    (void)argc;
    luat_pc_pcap_writer_t w;
    uint8_t packet[752] = {0x45, 0, 2, 0xf0};
    assert(luat_pc_pcap_writer_init(&w, argv[1], 1700000000123ULL, 100) == -1);
    assert(luat_pc_pcap_writer_init(&w, argv[1], 1700000000123ULL, 1560) == 0);
    assert(luat_pc_pcap_writer_packet(&w, 1700000000123ULL, NULL, 128, 752) == -1);
    assert(luat_pc_pcap_writer_packet(&w, 1700000000123ULL, packet, 753, 752) == -1);
    for (int i = 0; i < 3; ++i)
        assert(luat_pc_pcap_writer_packet(&w, 1700000000123ULL + i, packet, 752, 752) == 0);
    assert(luat_pc_pcap_writer_close(&w) == 0);
    /* Same session timestamp and initial index: existing files must not be overwritten. */
    assert(luat_pc_pcap_writer_init(&w, argv[1], 1700000000123ULL, LUAT_PC_PCAP_FILE_LIMIT) == 0);
    assert(luat_pc_pcap_writer_packet(&w, 1700000001123ULL, packet, 128, 752) == 0);
    assert(luat_pc_pcap_writer_flush(&w) == 0);
    assert(luat_pc_pcap_writer_close(&w) == 0);
    return 0;
}
'''

FAULT_SOURCE = r'''
#include <stdio.h>
#include <stdlib.h>
#include <errno.h>
static int fault, packets;
static FILE *test_fdopen(int fd, const char *mode) {
    if (fault == 1) { errno = ENOMEM; return NULL; }
#ifdef _WIN32
    return _fdopen(fd, mode);
#else
    return fdopen(fd, mode);
#endif
}
static int test_setvbuf(FILE *f, char *b, int mode, size_t n) {
    return fault == 2 ? -1 : setvbuf(f, b, mode, n);
}
static size_t test_fwrite(const void *p, size_t size, size_t n, FILE *f) {
    if ((fault == 3 && n == 24) || (fault == 4 && n != 24 && ++packets == 2))
        return fwrite(p, size, 8, f);
    return fwrite(p, size, n, f);
}
#ifdef _WIN32
#define _fdopen test_fdopen
#else
#define fdopen test_fdopen
#endif
#define setvbuf test_setvbuf
#define fwrite test_fwrite
#include "luat_pc_pcap_writer.c"
#include <assert.h>
int main(int argc, char **argv) {
    (void)argc;
    luat_pc_pcap_writer_t w;
    uint8_t ip[128] = {0x45};
    fault = atoi(argv[2]);
    assert(luat_pc_pcap_writer_init(&w, argv[1], 1700000000000ULL, LUAT_PC_PCAP_FILE_LIMIT) == 0);
    if (fault == 4) assert(luat_pc_pcap_writer_packet(&w, 1700000000000ULL, ip, 128, 256) == 0);
    assert(luat_pc_pcap_writer_packet(&w, 1700000000001ULL, ip, 128, 256) == -1);
    assert(luat_pc_pcap_writer_close(&w) == 0);
    return 0;
}
'''


def read_pcap(path):
    data = path.read_bytes()
    assert struct.unpack_from("<IHHIIII", data) == (0xA1B2C3D4, 2, 4, 0, 0, 1500, 101)
    packets, offset = [], 24
    while offset < len(data):
        sec, usec, captured, original = struct.unpack_from("<IIII", data, offset)
        offset += 16
        packet = data[offset:offset + captured]
        assert len(packet) == captured and 0 < captured <= original <= 65535
        assert usec < 1000000 and packet[0] >> 4 in (4, 6)
        packets.append((sec, usec, captured, original, packet))
        offset += captured
    assert offset == len(data), "partial record"
    return packets


def main():
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        source, exe = root / "writer_test.c", root / "writer_test.exe"
        source.write_text(SOURCE, encoding="utf-8")
        subprocess.run(["gcc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-I", str(PORT),
                        str(source), str(PORT / "luat_pc_pcap_writer.c"), "-o", str(exe)], check=True)
        subprocess.run([str(exe), str(root)], check=True)
        files = sorted(root.glob("*.pcap"))
        assert [p.stat().st_size for p in files] == [1560, 792, 168]
        packets = [packet for file in files for packet in read_pcap(file)]
        assert [(p[2], p[3]) for p in packets] == [(752, 752)] * 3 + [(128, 752)]
        assert [(p[0], p[1]) for p in packets] == [
            (1700000000, 123000), (1700000000, 124000), (1700000000, 125000), (1700000001, 123000)]
        assert all(p[4] == bytes([0x45, 0, 2, 0xf0]) + bytes(p[2] - 4) for p in packets)
        fault_source, fault_exe = root / "fault.c", root / "fault.exe"
        fault_source.write_text(FAULT_SOURCE, encoding="utf-8")
        subprocess.run(["gcc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-I", str(PORT),
                        str(fault_source), "-o", str(fault_exe)], check=True)
        for fault in range(1, 5):
            directory = root / f"fault_{fault}"
            directory.mkdir()
            subprocess.run([str(fault_exe), str(directory), str(fault)], check=True)
            paths = list(directory.glob("*.pcap"))
            if fault < 4:
                assert not paths, "incomplete global header must not leave a PCAP file"
            else:
                assert len(paths) == 1 and len(read_pcap(paths[0])) == 1
                assert paths[0].stat().st_size == 168, "partial packet must be removed"
        print("PASS PCAP writer: exact rotation boundary, fresh sessions, exclusive files, RAW101, timestamps and truncation")
        print("PASS writer failures: fdopen, setvbuf, partial global header and partial packet cleanup")


if __name__ == "__main__":
    main()
