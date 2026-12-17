#pragma once
#include <stdbool.h>
#include <curl/curl.h>

typedef struct {
    CURLcode status;
    long reply;
    bool read_complete;
} SMTPResponse;

// Blocking, one fresh connection per call. A preconnected socket is used only by local tests.
SMTPResponse smtp_submit(const char *url, const char *username, const char *secret, bool oauth,
                         const char *from, const char *const *recipients, size_t count,
                         const char *path, int test_socket, const char *test_ca);
