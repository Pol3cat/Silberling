#include "CDZugriff.h"
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#ifdef __APPLE__
#include <IOKit/storage/IOCDMediaBSDClient.h>
#include <IOKit/storage/IOCDTypes.h>

int sb_cd_open(const char *path) {
    int fd = open(path, O_RDONLY | O_NONBLOCK);
    return fd < 0 ? -errno : fd;
}

void sb_cd_close(int fd) { if (fd >= 0) close(fd); }

int sb_cd_read_toc(int fd, uint8_t format, uint8_t *buffer, uint16_t length) {
    dk_cd_read_toc_t r;
    memset(&r, 0, sizeof r);
    memset(buffer, 0, length);
    r.format = format;
    r.formatAsTime = 1;
    r.address.session = 0;
    r.bufferLength = length;
    r.buffer = buffer;
    if (ioctl(fd, DKIOCCDREADTOC, &r) < 0) return -errno;
    return r.bufferLength;
}

static int read_area(int fd, uint32_t lba, uint32_t count, uint8_t area,
                     uint32_t sectorSize, uint8_t *buffer) {
    dk_cd_read_t r;
    memset(&r, 0, sizeof r);
    r.offset = (uint64_t)lba * sectorSize;
    r.sectorArea = area;
    r.sectorType = kCDSectorTypeCDDA;
    r.bufferLength = count * sectorSize;
    r.buffer = buffer;
    if (ioctl(fd, DKIOCCDREAD, &r) < 0) return -errno;
    return (int)r.bufferLength;
}

int sb_cd_read_audio(int fd, uint32_t lba, uint32_t count, uint8_t *buffer) {
    return read_area(fd, lba, count, kCDSectorAreaUser, SB_SEKTOR_AUDIO, buffer);
}

int sb_cd_read_audio_c2(int fd, uint32_t lba, uint32_t count, uint8_t *buffer) {
    return read_area(fd, lba, count, kCDSectorAreaUser | kCDSectorAreaErrorFlags,
                     SB_SEKTOR_AUDIO + SB_SEKTOR_C2, buffer);
}

int sb_cd_read_subq(int fd, uint32_t lba, uint32_t count, uint8_t *buffer) {
    return read_area(fd, lba, count, kCDSectorAreaSubChannelQ, SB_SEKTOR_Q, buffer);
}

int sb_cd_read_isrc(int fd, uint8_t track, char out[13]) {
    dk_cd_read_isrc_t r;
    memset(&r, 0, sizeof r);
    r.track = track;
    if (ioctl(fd, DKIOCCDREADISRC, &r) < 0) return -errno;
    memcpy(out, r.isrc, 12);
    out[12] = 0;
    return 12;
}

int sb_cd_read_mcn(int fd, char out[14]) {
    dk_cd_read_mcn_t r;
    memset(&r, 0, sizeof r);
    if (ioctl(fd, DKIOCCDREADMCN, &r) < 0) return -errno;
    memcpy(out, r.mcn, 13);
    out[13] = 0;
    return 13;
}

int sb_cd_set_speed(int fd, uint16_t kbs) {
    return ioctl(fd, DKIOCCDSETSPEED, &kbs) < 0 ? -errno : 0;
}

#else  // Nur für Tests außerhalb von macOS

int sb_cd_open(const char *p) { (void)p; return -ENODEV; }
void sb_cd_close(int fd) { (void)fd; }
int sb_cd_read_toc(int fd, uint8_t f, uint8_t *b, uint16_t l) { (void)fd;(void)f;(void)b;(void)l; return -ENODEV; }
int sb_cd_read_audio(int fd, uint32_t l, uint32_t c, uint8_t *b) { (void)fd;(void)l;(void)c;(void)b; return -ENODEV; }
int sb_cd_read_audio_c2(int fd, uint32_t l, uint32_t c, uint8_t *b) { (void)fd;(void)l;(void)c;(void)b; return -ENODEV; }
int sb_cd_read_subq(int fd, uint32_t l, uint32_t c, uint8_t *b) { (void)fd;(void)l;(void)c;(void)b; return -ENODEV; }
int sb_cd_read_isrc(int fd, uint8_t t, char o[13]) { (void)fd;(void)t;(void)o; return -ENODEV; }
int sb_cd_read_mcn(int fd, char o[14]) { (void)fd;(void)o; return -ENODEV; }
int sb_cd_set_speed(int fd, uint16_t k) { (void)fd;(void)k; return -ENODEV; }
#endif
