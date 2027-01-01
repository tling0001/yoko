#define _XOPEN_SOURCE 700
#include <yoko.h>

#include <sqlite3.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int failures;

static int cancel_search(void *context) {
    int *calls = context;
    return ++*calls == 2;
}

static void expect(int condition, const char *what) {
    if (condition)
        return;
    fprintf(stderr, "fail: %s\n", what);
    ++failures;
}

static void expect_ok(yk_status status, const char *what) {
    if (status == YK_OK)
        return;
    fprintf(stderr, "fail: %s: %s\n", what, yk_status_name(status));
    ++failures;
}

static void add_history(yk_store *store, const char *url, const char *title,
                        int64_t when) {
    expect_ok(yk_store_history_add(store, url, title, when), "add history");
}

static void test_history(void) {
    yk_store *store = NULL;
    yk_pages pages = {0};
    size_t i;

    expect_ok(yk_store_open(":memory:", &store), "open memory store");
    add_history(store, "https://example.com/a", "A", 100);
    add_history(store, "https://example.com/b", "B", 300);
    add_history(store, "https://example.com/a", "", 500);
    expect_ok(yk_store_history_list(store, 0, 10, &pages), "list history");
    expect(pages.count == 2, "a repeat visit updates a row");
    expect(strcmp(pages.items[0].url, "https://example.com/a") == 0,
           "the repeat visit moves the page to the front");
    expect(pages.items[0].visits == 2, "visit count is kept");
    expect(strcmp(pages.items[0].title, "A") == 0, "an empty title keeps the old one");
    expect(pages.items[1].time_ms == 300, "time is kept");
    yk_pages_free(&pages);

    expect_ok(yk_store_history_title(store, "https://example.com/b", "New"), "rename");
    expect_ok(yk_store_history_list(store, 0, 1, &pages), "list after rename");
    expect(strcmp(pages.items[0].title, "A") == 0, "list is newest first");
    yk_pages_free(&pages);

    for (i = 0; i < YK_STORE_HISTORY_LIMIT + 10; ++i) {
        char url[128];
        snprintf(url, sizeof(url), "https://example.com/page-%zu", i);
        add_history(store, url, "P", 1000 + (int64_t)i);
    }
    expect_ok(yk_store_history_list(store, 0, YK_STORE_HISTORY_LIMIT + 1, &pages),
              "list capped history");
    expect(pages.count == YK_STORE_HISTORY_LIMIT, "history stays at its limit");
    expect(strcmp(pages.items[0].url, "https://example.com/page-4105") == 0,
           "the newest page remains");
    yk_pages_free(&pages);

    expect_ok(yk_store_history_clear(store), "clear history");
    expect_ok(yk_store_history_list(store, 0, 10, &pages), "empty history");
    expect(pages.count == 0, "clear removes history");
    yk_pages_free(&pages);

    add_history(store, "https://a.example/one", "One", 10);
    add_history(store, "https://a.example/two", "Two", 20);
    add_history(store, "https://b.example/", "Bee", 30);
    add_history(store, "https://a.example/one", "", 40);
    expect_ok(yk_store_history_most_visited(store, 5, &pages), "most visited");
    expect(pages.count == 2, "most visited keeps one page per host");
    expect(strcmp(pages.items[0].url, "https://a.example/one") == 0,
           "most visited orders by visit count");
    expect(strcmp(pages.items[1].url, "https://b.example/") == 0,
           "the other host is kept");
    yk_pages_free(&pages);

    expect(yk_store_history_add(store, "", "x", 1) == YK_ERR_INVALID,
           "empty history url is refused");
    expect(yk_store_history_add(store, "https://example.com/a", "x", -1) == YK_ERR_INVALID,
           "negative time is refused");
    expect_ok(yk_store_close(store), "close memory store");
}

static void test_lists(void) {
    yk_store *store = NULL;
    yk_pages pages = {0};
    yk_tabs tabs = {0};
    size_t i;

    expect_ok(yk_store_open(":memory:", &store), "open memory store");
    expect_ok(yk_store_bookmark_add(store, "https://a.example/", "A", 10), "bookmark");
    expect_ok(yk_store_bookmark_add(store, "https://a.example/", "Again", 20), "duplicate bookmark");
    expect_ok(yk_store_bookmark_add(store, "https://b.example/", "B", 30), "bookmark b");
    expect_ok(yk_store_bookmark_list(store, 0, 10, &pages), "list bookmarks");
    expect(pages.count == 2, "bookmarks are unique");
    expect(strcmp(pages.items[0].url, "https://b.example/") == 0, "newest bookmark first");
    yk_pages_free(&pages);

    expect_ok(yk_store_history_add(store, "https://order.example/", "History order", 50),
              "history for the order test");
    expect_ok(yk_store_bookmark_add(store, "https://order.example/", "Bookmark order", 60),
              "bookmark for the order test");
    expect_ok(yk_store_suggest(store, "order.example", 10, &pages), "suggest order");
    expect(pages.count == 1 && pages.items[0].visits == 0,
           "a bookmark is returned before the history page with the same url");
    yk_pages_free(&pages);

    for (i = 3; i < YK_STORE_BOOKMARK_LIMIT; ++i) {
        char url[128];
        snprintf(url, sizeof(url), "https://%zu.example/", i);
        expect_ok(yk_store_bookmark_add(store, url, "B", 100 + (int64_t)i), "fill bookmarks");
    }
    expect(yk_store_bookmark_add(store, "https://over.example/", "Over", 1) == YK_ERR_LIMIT,
           "a bookmark past the limit is refused");
    int checks = 0;
    expect(yk_store_suggest_until(store, "example", 64, &pages, cancel_search, &checks) ==
               YK_ERR_BUSY && !pages.count && !pages.items, "cancel scan and release partial matches");
    expect_ok(yk_store_suggest(store, "b.example", 10, &pages), "suggest");
    expect(pages.count == 1, "suggestion matches a title or url");
    expect(strcmp(pages.items[0].url, "https://b.example/") == 0, "suggestion url");
    yk_pages_free(&pages);

    expect(yk_store_closed_add(store, "about:blank", "Blank", 1) == YK_ERR_INVALID,
           "about:blank is not a closed tab");
    expect(yk_store_closed_add(store, "", "Empty", 1) == YK_ERR_INVALID,
           "an empty closed tab is refused");
    for (i = 0; i < 12; ++i) {
        char url[128];
        snprintf(url, sizeof(url), "https://closed%zu.example/", i);
        expect_ok(yk_store_closed_add(store, url, "C", 100 + (int64_t)i), "closed tab");
    }
    expect_ok(yk_store_closed_list(store, &pages), "list closed tabs");
    expect(pages.count == YK_STORE_CLOSED_LIMIT, "closed tabs stay at ten");
    expect(strcmp(pages.items[0].url, "https://closed11.example/") == 0,
           "the newest closed tab is first");
    yk_pages_free(&pages);

    yk_tab input[2] = {
        {"https://one.example/", "One", 0, NULL, 0},
        {"", "New tab", 1, NULL, 0}
    };
    expect_ok(yk_store_tabs_save(store, input, 2, 1), "save tabs");
    expect_ok(yk_store_tabs_load(store, &tabs), "load tabs");
    expect(tabs.count == 2 && tabs.selected == 1, "tabs and selection survive");
    expect(strcmp(tabs.items[1].url, "") == 0, "an empty tab url is kept");
    yk_tabs_free(&tabs);
    expect(yk_store_tabs_save(store, input, 2, 2) == YK_ERR_INVALID,
           "out-of-range selection is refused");
    expect_ok(yk_store_close(store), "close memory store");
}

static void test_sites_and_marker(void) {
    yk_store *store = NULL;
    yk_site_entries entries = {0};
    int value = 0;
    int found = 0;
    int interrupted = 0;

    expect_ok(yk_store_open(":memory:", &store), "open memory store");
    expect_ok(yk_store_site_set(store, "WWW.Example.COM", YK_SITE_ADS, 0, 50),
              "site setting");
    expect_ok(yk_store_site_get(store, "example.com", YK_SITE_ADS, &value, &found),
              "read site setting");
    expect(found && value == 0, "host key matches");
    expect_ok(yk_store_site_get(store, "other.example", YK_SITE_ADS, &value, &found),
              "missing site setting");
    expect(!found, "a missing site is reported");
    expect_ok(yk_store_site_set(store, "example.com", YK_SITE_CERT, 1, 60), "certificate site");
    expect_ok(yk_store_site_list(store, YK_SITE_ADS, &entries), "list ads sites");
    expect(entries.count == 1 && strcmp(entries.items[0].host, "example.com") == 0,
           "site key stored without www");
    yk_site_entries_free(&entries);

    expect_ok(yk_store_run_check(store, &interrupted), "check run");
    expect(interrupted == 0, "a fresh store has no interrupted run");
    expect_ok(yk_store_run_begin(store, 1234), "begin run");
    expect_ok(yk_store_run_check(store, &interrupted), "check started run");
    expect(interrupted == 1, "an open run is interrupted");
    expect_ok(yk_store_run_stable(store), "mark run stable");
    expect_ok(yk_store_run_check(store, &interrupted), "check stable run");
    expect(interrupted == 0, "a stable run leaves no marker");
    expect(yk_store_site_set(store, "example.com", YK_SITE_ADS, 2, 1) == YK_ERR_INVALID,
           "site values are boolean");
    expect_ok(yk_store_close(store), "close memory store");
}

static void test_disk(void) {
    char path[] = "/tmp/yoko-store-XXXXXX";
    int fd = mkstemp(path);
    yk_store *store = NULL;
    yk_pages pages = {0};

    expect(fd >= 0, "temp file");
    if (fd < 0)
        return;
    close(fd);
    unlink(path);
    expect_ok(yk_store_open(path, &store), "open disk store");
    int found = 1;
    const char *url = "https://persist.example/";
    expect(yk_store_bookmark_contains(store, "", &found) == YK_ERR_INVALID && !found,
           "invalid lookup clears result");
    expect(yk_store_bookmark_contains(store, url, NULL) == YK_ERR_INVALID, "missing lookup result");
    expect_ok(yk_store_bookmark_add(store, url, "Saved", 42), "save bookmark");
    add_history(store, "https://persist.example/", "Persist", 42);
    expect_ok(yk_store_history_add(store, "https://persist.example/", "", 43),
              "second visit");
    unsigned char preview[] = {0xff, 0xd8, 0, 0xff, 0xd9};
    yk_tab entry = {"https://persist.example/", "Persist", 3, preview, sizeof(preview)};
    yk_tabs tabs = {0};
    expect_ok(yk_store_tabs_save(store, &entry, 1, 0), "save group");
    sqlite3 *db = NULL;
    expect(sqlite3_open(path, &db) == SQLITE_OK, "open preview test connection");
    expect(sqlite3_exec(db, "CREATE TRIGGER reject_preview BEFORE INSERT ON meta "
                            "WHEN NEW.name GLOB 'tabs.preview.*' "
                            "BEGIN SELECT RAISE(ABORT, 'preview write failed'); END",
                        NULL, NULL, NULL) == SQLITE_OK, "reject the next preview write");
    expect_ok(yk_store_tabs_save(store, &entry, 1, 0), "skip unchanged preview");
    entry.group_id = 4;
    unsigned char changed[] = {1, 2, 3};
    entry.preview = changed;
    entry.preview_size = sizeof(changed);
    expect(yk_store_tabs_save(store, &entry, 1, 0) != YK_OK, "report preview write failure");
    expect(sqlite3_exec(db, "DROP TRIGGER reject_preview", NULL, NULL, NULL) == SQLITE_OK,
           "allow preview writes again");
    expect(sqlite3_close(db) == SQLITE_OK, "close preview test connection");
    entry.preview_size = YK_STORE_PREVIEW_MAX + 1;
    expect(yk_store_tabs_save(store, &entry, 1, 0) == YK_ERR_INVALID, "reject oversized preview");
    entry.preview_size = 0;
    entry.preview = NULL;
    entry.group_id = YK_STORE_TAB_LIMIT + 1;
    expect(yk_store_tabs_save(store, &entry, 1, 0) == YK_ERR_INVALID, "reject invalid group");
    expect_ok(yk_store_close(store), "close disk store");
    expect_ok(yk_store_open(path, &store), "reopen disk store");
    expect_ok(yk_store_bookmark_contains(store, url, &found), "look up saved bookmark");
    expect(found, "bookmark survives reopen");
    expect_ok(yk_store_bookmark_contains(store, "https://persist.example/?q", &found), "check query");
    expect(!found, "bookmark requires exact url");
    expect_ok(yk_store_bookmark_remove(store, url), "remove saved bookmark");
    expect_ok(yk_store_bookmark_contains(store, url, &found), "look up removed bookmark");
    expect(!found, "removed bookmark is absent");
    expect_ok(yk_store_tabs_load(store, &tabs), "reload group");
    expect(tabs.count == 1 && tabs.items[0].group_id == 3, "group survives failed save");
    expect(tabs.items[0].preview_size == sizeof(preview) &&
           !memcmp(tabs.items[0].preview, preview, sizeof(preview)), "preview survives reopen");
    yk_tabs_free(&tabs);
    entry.group_id = 0;
    expect_ok(yk_store_tabs_save(store, &entry, 1, 0), "ungroup");
    expect_ok(yk_store_tabs_load(store, &tabs), "read ungrouped tab");
    expect(tabs.count == 1 && tabs.items[0].group_id == 0, "group cleared");
    expect(!tabs.items[0].preview && !tabs.items[0].preview_size, "old preview removed");
    yk_tabs_free(&tabs);
    expect_ok(yk_store_history_list(store, 0, 10, &pages), "read persisted history");
    expect(pages.count == 1 && pages.items[0].visits == 2, "history persisted");
    yk_pages_free(&pages);
    expect_ok(yk_store_close(store), "close disk store");
    unlink(path);
}

static void test_bad_open(void) {
    yk_store *store = NULL;
    expect(yk_store_open("relative.sqlite", &store) == YK_ERR_INVALID,
           "a relative store path is refused");
    expect(store == NULL, "a refused open leaves no store");
    expect(yk_store_open("/tmp/../tmp/yoko.sqlite", &store) == YK_ERR_INVALID,
           "a parent component is refused");
}

int main(void) {
    test_history();
    test_lists();
    test_sites_and_marker();
    test_disk();
    test_bad_open();
    return failures ? 1 : 0;
}
