#include "CSMTP.h"
#include <sys/stat.h>
#include <unistd.h>

struct upload {
    FILE *file;
    off_t remaining;
    bool read_error;
};

// libcurl can otherwise submit anonymously if AUTH is absent from EHLO.
// At this point login has finished, but MAIL FROM has not been sent.
static int require_login(void *context, char *remote, char *local, int port, int local_port) {
    long code = 0;
    curl_easy_getinfo((CURL *)context, CURLINFO_RESPONSE_CODE, &code);
    return code == 235 ? CURL_PREREQFUNC_OK : CURL_PREREQFUNC_ABORT;
}

static size_t read_message(char *data, size_t size, size_t count, void *context) {
    struct upload *upload = context;
    if (!upload->remaining) return 0;
    size_t n = size * count;
    if (n > (size_t)upload->remaining) n = (size_t)upload->remaining;
    if (fread(data, 1, n, upload->file) != n) {
        upload->read_error = true;
        return CURL_READFUNC_ABORT;
    }
    upload->remaining -= n;
    return n;
}

static curl_socket_t test_open(void *context, curlsocktype purpose, struct curl_sockaddr *address) {
    return dup(*(int *)context);
}

static int test_connected(void *context, curl_socket_t fd, curlsocktype purpose) {
    return CURL_SOCKOPT_ALREADY_CONNECTED;
}

// Failing to set a required option must stop the submission before connecting.
#define SET(option, value) do { \
    result.status = curl_easy_setopt(curl, option, value); \
    if (result.status != CURLE_OK) goto cleanup; \
} while (0)

SMTPResponse smtp_submit(const char *url, const char *username, const char *secret, bool oauth,
                         const char *from, const char *const *recipients, size_t count,
                         const char *path, int test_socket, const char *test_ca) {
    SMTPResponse result = { .status = CURLE_READ_ERROR };
    struct stat info;
    bool verify = path == NULL;
    struct upload upload = { .file = verify ? NULL : fopen(path, "rb") };
    if (!verify && !upload.file) return result;
    CURL *curl = NULL;
    struct curl_slist *addresses = NULL;
    if (!verify) {
        if (fstat(fileno(upload.file), &info) || !S_ISREG(info.st_mode) || info.st_size <= 0) goto cleanup;
        upload.remaining = info.st_size;
    }
    result.status = CURLE_FAILED_INIT;
    curl = curl_easy_init();
    if (!curl || (!verify && !count)) goto cleanup;
    for (size_t i = 0; i < count; i++) {
        struct curl_slist *next = curl_slist_append(addresses, recipients[i]);
        if (!next) goto cleanup;
        addresses = next;
    }

    SET(CURLOPT_URL, url);
    SET(CURLOPT_PROXY, "");
    SET(CURLOPT_NOSIGNAL, 1L);
    SET(CURLOPT_CONNECTTIMEOUT, 20L);
    SET(CURLOPT_TIMEOUT, test_socket >= 0 ? 10L : 180L);
    SET(CURLOPT_USE_SSL, (long)CURLUSESSL_ALL);
    SET(CURLOPT_SSL_VERIFYPEER, 1L);
    SET(CURLOPT_SSL_VERIFYHOST, 2L);
    SET(CURLOPT_PREREQFUNCTION, require_login);
    SET(CURLOPT_PREREQDATA, curl);
    if (test_socket >= 0) {
        SET(CURLOPT_OPENSOCKETFUNCTION, test_open);
        SET(CURLOPT_OPENSOCKETDATA, &test_socket);
        SET(CURLOPT_SOCKOPTFUNCTION, test_connected);
        if (test_ca) SET(CURLOPT_CAINFO, test_ca);
    }
    SET(CURLOPT_USERNAME, username);
    if (oauth) {
        SET(CURLOPT_LOGIN_OPTIONS, "AUTH=XOAUTH2");
        SET(CURLOPT_XOAUTH2_BEARER, secret);
    } else {
        SET(CURLOPT_PASSWORD, secret);
    }
    if (verify) {
        SET(CURLOPT_CUSTOMREQUEST, "NOOP");
    } else {
        SET(CURLOPT_MAIL_FROM, from);
        SET(CURLOPT_MAIL_RCPT, addresses);
        SET(CURLOPT_MAIL_RCPT_ALLOWFAILS, 0L);
        SET(CURLOPT_UPLOAD, 1L);
        SET(CURLOPT_READFUNCTION, read_message);
        SET(CURLOPT_READDATA, &upload);
        SET(CURLOPT_INFILESIZE_LARGE, (curl_off_t)info.st_size);
    }
    result.status = curl_easy_perform(curl);
    if (upload.read_error)
        result.status = CURLE_READ_ERROR;
    else if (result.status == CURLE_ABORTED_BY_CALLBACK)
        result.status = CURLE_LOGIN_DENIED;
    result.read_complete = !verify && upload.remaining == 0;
    curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &result.reply);

cleanup:
    if (curl) curl_easy_cleanup(curl);
    curl_slist_free_all(addresses);
    if (upload.file) fclose(upload.file);
    return result;
}
