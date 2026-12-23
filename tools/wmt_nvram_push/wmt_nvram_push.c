#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "Usage: %s <nvram_file> <wmtWifi_dev>\n", argv[0]);
        return 2;
    }
    int nfd = open(argv[1], O_RDONLY);
    if (nfd < 0) {
        perror("open nvram");
        return 1;
    }
    struct stat st;
    if (fstat(nfd, &st) != 0 || st.st_size <= 0 || st.st_size > 65536) {
        fprintf(stderr, "bad nvram size\n");
        close(nfd);
        return 1;
    }
    size_t hdr_len = 12; /* "WR-BUF:NVRAM" */
    size_t total = hdr_len + (size_t)st.st_size;
    unsigned char *buf = malloc(total);
    if (!buf) {
        close(nfd);
        return 1;
    }
    memcpy(buf, "WR-BUF:NVRAM", hdr_len);
    ssize_t r = read(nfd, buf + hdr_len, (size_t)st.st_size);
    close(nfd);
    if (r != st.st_size) {
        perror("read nvram");
        free(buf);
        return 1;
    }
    int wfd = open(argv[2], O_WRONLY);
    if (wfd < 0) {
        perror("open wmtWifi");
        free(buf);
        return 1;
    }
    ssize_t w = write(wfd, buf, total);
    if (w < 0) {
        fprintf(stderr, "write NVRAM failed errno=%d (%s)\n", errno, strerror(errno));
        close(wfd);
        free(buf);
        return 1;
    }
    printf("pushed NVRAM %zd/%zu bytes to %s\n", w, total, argv[2]);
    close(wfd);
    free(buf);
    return 0;
}
