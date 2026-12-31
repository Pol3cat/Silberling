#include "MP3Kern.h"
#include "../Lame/lame.h"
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>

int sb_mp3_write(const char *path, const uint8_t *pcm, uint64_t frames,
                 const uint8_t *tag, size_t tagLength, int bitrate) {
    enum { STEP = 11520, BUFFER = STEP * 5 / 4 + 7200 };
    int rc = 0;
    lame_t l = lame_init();
    if (!l) return -1;
    lame_set_in_samplerate(l, 44100);
    lame_set_out_samplerate(l, 44100);
    lame_set_num_channels(l, 2);
    lame_set_mode(l, JOINT_STEREO);
    lame_set_quality(l, 2);
    lame_set_num_samples(l, (unsigned long)frames);
    lame_set_write_id3tag_automatic(l, 0);
    lame_set_bWriteVbrTag(l, 1);
    if (bitrate == 0) {
        lame_set_VBR(l, vbr_mtrh);
        lame_set_VBR_q(l, 0);
    } else {
        lame_set_VBR(l, vbr_off);
        lame_set_brate(l, bitrate);
    }
    if (lame_init_params(l) < 0) { lame_close(l); return -2; }

    unsigned char *buffer = malloc(BUFFER);
    FILE *f = buffer ? fopen(path, "wb") : NULL;
    if (!f) { rc = errno ? errno : ENOMEM; free(buffer); lame_close(l); return rc; }
    if (tagLength && fwrite(tag, 1, tagLength, f) != tagLength) rc = errno ? errno : EIO;

    short *samples = malloc(STEP * 4);
    if (!samples && rc == 0) rc = ENOMEM;
    for (uint64_t pos = 0; pos < frames && rc == 0; pos += STEP) {
        int n = frames - pos < STEP ? (int)(frames - pos) : STEP;
        for (int i = 0; i < n * 2; i++) {
            const uint8_t *p = pcm + pos * 4 + (uint64_t)i * 2;
            samples[i] = (short)(p[0] | p[1] << 8);
        }
        int bytes = lame_encode_buffer_interleaved(l, samples, n, buffer, BUFFER);
        if (bytes < 0) rc = bytes;
        else if (fwrite(buffer, 1, (size_t)bytes, f) != (size_t)bytes) rc = errno ? errno : EIO;
    }
    if (rc == 0) {
        int bytes = lame_encode_flush(l, buffer, BUFFER);
        if (bytes < 0) rc = bytes;
        else if (fwrite(buffer, 1, (size_t)bytes, f) != (size_t)bytes) rc = errno ? errno : EIO;
    }
    if (rc == 0) {      // Info-Rahmen am Anfang: genaue Länge und Sprungtabelle
        size_t n = lame_get_lametag_frame(l, buffer, BUFFER);
        if (n > 0 && n <= BUFFER &&
            (fseek(f, (long)tagLength, SEEK_SET) != 0 || fwrite(buffer, 1, n, f) != n)) rc = errno ? errno : EIO;
    }
    free(samples);
    free(buffer);
    lame_close(l);
    if (fclose(f) != 0 && rc == 0) rc = errno;
    return rc;
}
