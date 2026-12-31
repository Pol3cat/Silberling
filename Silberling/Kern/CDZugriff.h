// Direkter Zugriff auf das CD-Laufwerk über die ioctl-Schnittstelle von macOS.
#ifndef CDZUGRIFF_H
#define CDZUGRIFF_H
#include <stdint.h>

#define SB_SEKTOR_AUDIO 2352
#define SB_SEKTOR_C2    294
#define SB_SEKTOR_Q     16

/// Öffnet z. B. /dev/rdisk4 nur zum Lesen. Rückgabe: Deskriptor oder -errno.
int sb_cd_open(const char *path);
void sb_cd_close(int fd);

/// Alle Lesefunktionen: Rückgabe >= 0 = gelesene Bytes, < 0 = -errno.
int sb_cd_read_toc(int fd, uint8_t format, uint8_t *buffer, uint16_t length);
int sb_cd_read_audio(int fd, uint32_t lba, uint32_t count, uint8_t *buffer);
/// Je Sektor 2352 Byte Audio, danach 294 Byte C2-Fehlerbits.
int sb_cd_read_audio_c2(int fd, uint32_t lba, uint32_t count, uint8_t *buffer);
int sb_cd_read_subq(int fd, uint32_t lba, uint32_t count, uint8_t *buffer);
int sb_cd_read_isrc(int fd, uint8_t track, char out[13]);
int sb_cd_read_mcn(int fd, char out[14]);
/// kB/s, 0xFFFF = Maximum
int sb_cd_set_speed(int fd, uint16_t kbs);
#endif
