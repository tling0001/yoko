#ifndef YOKO_CORE_YK_STORE_H
#define YOKO_CORE_YK_STORE_H

#include <stddef.h>
#include <stdint.h>

#include "yk_types.h"

#ifdef __cplusplus
extern "C" {
#endif

#define YK_STORE_URL_MAX 8192
#define YK_STORE_TITLE_MAX 512
#define YK_STORE_HISTORY_LIMIT 4096
#define YK_STORE_BOOKMARK_LIMIT 1024
#define YK_STORE_CLOSED_LIMIT 10
#define YK_STORE_TAB_LIMIT 64
#define YK_STORE_PREVIEW_MAX 65536

typedef struct yk_store yk_store;

typedef struct {
    char *url;
    char *title;
    int64_t time_ms;
    int64_t visits;
} yk_page;

typedef struct {
    yk_page *items;
    size_t count;
} yk_pages;

void yk_pages_free(yk_pages *pages);

typedef struct {
    char *url;
    char *title;
    unsigned group_id;
    unsigned char *preview;
    size_t preview_size;
} yk_tab;

typedef struct {
    yk_tab *items;
    size_t count;
    size_t selected;
} yk_tabs;

void yk_tabs_free(yk_tabs *tabs);

typedef enum {
    YK_SITE_DESKTOP = 1,
    YK_SITE_ADS = 2,
    YK_SITE_CERT = 3
} yk_site_key;

typedef struct {
    char *host;
    int value;
} yk_site_entry;

typedef struct {
    yk_site_entry *items;
    size_t count;
} yk_site_entries;

void yk_site_entries_free(yk_site_entries *entries);

/* path is an absolute file path or ":memory:"; it must not carry a parent
   component. the database is created with the current schema when missing */
yk_status yk_store_open(const char *path, yk_store **out);
yk_status yk_store_close(yk_store *store);

yk_status yk_store_history_add(yk_store *store, const char *url,
                               const char *title, int64_t at_ms);
yk_status yk_store_history_title(yk_store *store, const char *url,
                                 const char *title);
yk_status yk_store_history_remove(yk_store *store, const char *url);
yk_status yk_store_history_clear(yk_store *store);
/* newest first, at most limit rows, skipping offset rows */
yk_status yk_store_history_list(yk_store *store, size_t offset,
                                size_t limit, yk_pages *out);
/* one page per host, ordered by visits and then time, descending */
yk_status yk_store_history_most_visited(yk_store *store, size_t limit,
                                        yk_pages *out);

yk_status yk_store_bookmark_contains(yk_store *store, const char *url, int *found);
yk_status yk_store_bookmark_add(yk_store *store, const char *url,
                                const char *title, int64_t at_ms);
yk_status yk_store_bookmark_remove(yk_store *store, const char *url);
yk_status yk_store_bookmark_clear(yk_store *store);
yk_status yk_store_bookmark_list(yk_store *store, size_t offset,
                                 size_t limit, yk_pages *out);

/* empty and about:blank are refused */
yk_status yk_store_closed_add(yk_store *store, const char *url,
                              const char *title, int64_t at_ms);
yk_status yk_store_closed_remove(yk_store *store, const char *url);
yk_status yk_store_closed_clear(yk_store *store);
yk_status yk_store_closed_list(yk_store *store, yk_pages *out);

/* empty urls are the new tab page; selected must name an existing tab */
yk_status yk_store_tabs_save(yk_store *store, const yk_tab *tabs,
                             size_t count, size_t selected);
yk_status yk_store_tabs_load(yk_store *store, yk_tabs *out);

/* the marker survives a process that ends before yk_store_run_stable
   if you're reading this, i didn't make it past the splash screen */
yk_status yk_store_run_check(yk_store *store, int *interrupted);
yk_status yk_store_run_begin(yk_store *store, int64_t at_ms);
yk_status yk_store_run_stable(yk_store *store);

/* hosts are lower-case site keys; a host outside the store yields found = 0 */
yk_status yk_store_site_get(yk_store *store, const char *host,
                            yk_site_key key, int *value, int *found);
yk_status yk_store_site_set(yk_store *store, const char *host,
                            yk_site_key key, int value, int64_t at_ms);
yk_status yk_store_site_remove(yk_store *store, const char *host,
                               yk_site_key key);
yk_status yk_store_site_list(yk_store *store, yk_site_key key,
                             yk_site_entries *out);

/* bookmarks first, then history by visits and time; urls are deduplicated and
   an empty query matches every page */
typedef int (*yk_cancel_check)(void *context);
yk_status yk_store_suggest_until(yk_store *store, const char *query, size_t limit,
                                 yk_pages *out, yk_cancel_check cancelled, void *context);
yk_status yk_store_suggest(yk_store *store, const char *query, size_t limit,
                           yk_pages *out);

#ifdef __cplusplus
}
#endif

#endif
