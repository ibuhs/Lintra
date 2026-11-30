/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "UbuntuNative.h"

#include <TargetConditionals.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

#define OFFSET_MASK UINT64_C(0x00fffffffffffe00)
#define COMPRESSED (UINT64_C(1) << 62)
#define MAX_DISK_SIZE (UINT64_C(64) << 30)

static uint32_t read_be32(const uint8_t *p) {
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

static uint64_t read_be64(const uint8_t *p) {
    return (uint64_t)read_be32(p) << 32 | read_be32(p + 4);
}

static bool read_at(int fd, uint64_t size, uint64_t offset, void *data, size_t length) {
    if (offset > size || length > size - offset) return false;
    return pread(fd, data, length, (off_t)offset) == (ssize_t)length;
}

static bool is_zero_block(const uint8_t *data, size_t length) {
    static const uint8_t zeros[65536];
    while (length) {
        size_t count = length < sizeof zeros ? length : sizeof zeros;
        if (memcmp(data, zeros, count)) return false;
        data += count;
        length -= count;
    }
    return true;
}

static bool inflate_cluster(int fd, uint64_t size, unsigned bits, uint64_t entry,
                            uint8_t *compressed, uint8_t *data, size_t cluster) {
    unsigned shift = 70 - bits;
    uint64_t offset = entry & ((UINT64_C(1) << shift) - 1);
    uint64_t sectors = ((entry & (COMPRESSED - 1)) >> shift) + 1;
    uint64_t bytes = sectors * 512 - (offset & 511);
    if (bytes > cluster + 512 || !read_at(fd, size, offset, compressed, (size_t)bytes)) return false;

    z_stream stream = {
        .next_in = compressed, .avail_in = (uInt)bytes,
        .next_out = data, .avail_out = (uInt)cluster
    };
    if (inflateInit2(&stream, -12) != Z_OK) return false;
    int result = inflate(&stream, Z_FINISH);
    bool valid = result == Z_STREAM_END && stream.total_out == cluster;
    inflateEnd(&stream);
    return valid;
}

static int expand(int input, int output, uint64_t input_size, uint64_t minimum_size) {
    uint8_t header[104];
    if (!read_at(input, input_size, 0, header, sizeof header) || read_be32(header) != 0x514649fb) return EINVAL;

    uint32_t version = read_be32(header + 4);
    unsigned bits = read_be32(header + 20);
    uint64_t virtual_size = read_be64(header + 24);
    uint32_t l1_count = read_be32(header + 36);
    uint64_t l1_offset = read_be64(header + 40);
    if ((version != 2 && version != 3) || bits < 9 || bits > 21 ||
        virtual_size == 0 || virtual_size > MAX_DISK_SIZE || minimum_size > MAX_DISK_SIZE ||
        read_be64(header + 8) || read_be32(header + 16) || read_be32(header + 32) ||
        (version == 3 && read_be64(header + 72))) return ENOTSUP;

    size_t cluster = (size_t)1 << bits;
    size_t entries = cluster / sizeof(uint64_t);
    uint64_t l2_span = cluster * (uint64_t)entries;
    uint64_t tables = (virtual_size + l2_span - 1) / l2_span;
    if (tables > l1_count || l1_offset % cluster || l1_offset > input_size ||
        tables * sizeof(uint64_t) > input_size - l1_offset) return EINVAL;

    uint64_t final_size = virtual_size > minimum_size ? virtual_size : minimum_size;
    if (ftruncate(output, (off_t)final_size) < 0) return errno;
    uint8_t *scratch = malloc(cluster * 3 + 512);
    if (!scratch) return ENOMEM;
    uint8_t *l2 = scratch;
    uint8_t *data = scratch + cluster;
    uint8_t *compressed = scratch + cluster * 2;
    int error = 0;
    for (uint64_t table = 0; table < tables && !error; ++table) {
        uint8_t l1[8];
        if (!read_at(input, input_size, l1_offset + table * sizeof l1, l1, sizeof l1)) {
            error = EINVAL;
            break;
        }
        uint64_t l2_offset = read_be64(l1) & OFFSET_MASK;
        if (!l2_offset) continue;
        if (l2_offset % cluster || !read_at(input, input_size, l2_offset, l2, cluster)) {
            error = EINVAL;
            break;
        }
        uint64_t guest = table * l2_span;
        for (size_t i = 0; i < entries && guest < virtual_size; ++i, guest += cluster) {
            uint64_t entry = read_be64(l2 + i * sizeof(uint64_t));
            if (!entry) continue;

            if (entry & COMPRESSED) {
                if (!inflate_cluster(input, input_size, bits, entry, compressed, data, cluster)) {
                    error = EINVAL;
                    break;
                }
            } else {
                uint64_t offset = entry & OFFSET_MASK;
                if ((entry & 1) || !offset) continue;
                if (offset % cluster || !read_at(input, input_size, offset, data, cluster)) {
                    error = EINVAL;
                    break;
                }
            }
            size_t length = virtual_size - guest < cluster ? (size_t)(virtual_size - guest) : cluster;
            if (is_zero_block(data, length)) continue;
            if (pwrite(output, data, length, (off_t)guest) != (ssize_t)length) {
                error = errno ? errno : EIO;
                break;
            }
        }
    }
    free(scratch);
    return error;
}

int ubuntu_expand_image(const char *source, const char *destination, uint64_t minimum_size) {
    int input = open(source, O_RDONLY | O_CLOEXEC);
    if (input < 0) return errno;
    int output = open(destination, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (output < 0) {
        int error = errno;
        close(input);
        return error;
    }

    struct stat info;
    int error = fstat(input, &info) < 0 ? errno : expand(input, output, (uint64_t)info.st_size, minimum_size);
    if (!error && fsync(output) < 0) error = errno;
    close(output);
    close(input);
    if (error) unlink(destination);
    return error;
}

#if !TARGET_OS_SIMULATOR
#include <lzma.h>
#include <stdio.h>

static int decode_xz(FILE *input, FILE *output, uint64_t minimum_size) {
    lzma_stream stream = LZMA_STREAM_INIT;
    if (lzma_stream_decoder(&stream, UINT64_C(128) << 20, LZMA_CONCATENATED) != LZMA_OK) {
        return ENOMEM;
    }
    uint8_t in[65536], out[65536];
    lzma_action action = LZMA_RUN;
    int error = 0;
    while (!error) {
        if (stream.avail_in == 0 && action == LZMA_RUN) {
            stream.next_in = in;
            stream.avail_in = fread(in, 1, sizeof in, input);
            if (ferror(input)) {
                error = EIO;
                break;
            }
            if (feof(input)) action = LZMA_FINISH;
        }
        stream.next_out = out;
        stream.avail_out = sizeof out;
        lzma_ret status = lzma_code(&stream, action);
        if (status != LZMA_OK && status != LZMA_STREAM_END) {
            error = status == LZMA_MEM_ERROR || status == LZMA_MEMLIMIT_ERROR ? ENOMEM : EINVAL;
            break;
        }
        if (stream.total_out > MAX_DISK_SIZE) {
            error = EFBIG;
            break;
        }
        size_t length = sizeof out - stream.avail_out;
        if (is_zero_block(out, length)) {
            if (length && fseeko(output, (off_t)length, SEEK_CUR) != 0) error = errno;
        } else if (fwrite(out, 1, length, output) != length) {
            error = errno ? errno : EIO;
        }
        if (status == LZMA_STREAM_END) break;
    }
    uint64_t size = stream.total_out > minimum_size ? stream.total_out : minimum_size;
    if (!error && (fflush(output) != 0 || ftruncate(fileno(output), (off_t)size) != 0)) {
        error = errno;
    }
    lzma_end(&stream);
    return error;
}

int ubuntu_unpack_xz(const char *source, const char *destination, uint64_t minimum_size) {
    if (minimum_size > MAX_DISK_SIZE) return EFBIG;
    FILE *input = fopen(source, "rb");
    if (!input) return errno;
    FILE *output = fopen(destination, "wbx");
    if (!output) {
        int error = errno;
        fclose(input);
        return error;
    }
    int error = decode_xz(input, output, minimum_size);
    if (fclose(output) == EOF && !error) error = errno;
    fclose(input);
    if (error) unlink(destination);
    return error;
}
#else
int ubuntu_unpack_xz(const char *source, const char *destination, uint64_t minimum_size) {
    return ENOTSUP;
}
#endif
