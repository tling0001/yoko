#include "yk_store.h"

#include "yk_url.h"

#include <pthread.h>
#include <sqlite3.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#define YK_SCHEMA_VERSION 1

struct yk_store {
    sqlite3 *db;
    pthread_mutex_t lock;
};

static const char kSchema[] =
    "BEGIN IMMEDIATE;"
    "CREATE TABLE history ("
    " url TEXT PRIMARY KEY NOT NULL,"
    " title TEXT NOT NULL,"
    " last_visit_ms INTEGER NOT NULL,"
    " visits INTEGER NOT NULL);"
    "CREATE INDEX history_recent ON history(last_visit_ms DESC, url ASC);"
    "CREATE TABLE bookmarks ("
    " url TEXT PRIMARY KEY NOT NULL,"
    " title TEXT NOT NULL,"
    " added_ms INTEGER NOT NULL);"
    "CREATE INDEX bookmarks_recent ON bookmarks(added_ms DESC, url ASC);"
    "CREATE TABLE closed ("
    " url TEXT PRIMARY KEY NOT NULL,"
    " title TEXT NOT NULL,"
    " closed_ms INTEGER NOT NULL);"
    "CREATE INDEX closed_recent ON closed(closed_ms DESC);"
    "CREATE TABLE tabs ("
    " position INTEGER PRIMARY KEY NOT NULL,"
    " url TEXT NOT NULL,"
    " title TEXT NOT NULL);"
    "CREATE TABLE meta ("
    " name TEXT PRIMARY KEY NOT NULL,"
    " value TEXT NOT NULL);"
    "CREATE TABLE sites ("
    " host TEXT NOT NULL,"
    " kind INTEGER NOT NULL,"
    " value INTEGER NOT NULL,"
    " changed_ms INTEGER NOT NULL,"
    " PRIMARY KEY (host, kind));"
    "CREATE INDEX sites_by_kind ON sites(kind, changed_ms DESC);"
    "PRAGMA user_version=1;"
    "COMMIT;";

static yk_status yk_error_code(int code) {
    if (code == SQLITE_NOMEM)
        return YK_ERR_NOMEM;
    if (code == SQLITE_BUSY || code == SQLITE_LOCKED)
        return YK_ERR_BUSY;
    if (code == SQLITE_CONSTRAINT || code == SQLITE_MISUSE)
        return YK_ERR_INVALID;
    if (code == SQLITE_NOTADB || code == SQLITE_CORRUPT)
        return YK_ERR_CORRUPT;
    return YK_ERR_IO;
}

static int yk_path_is_local_absolute(const char *path) {
    const char *cursor;

    if (!path || path[0] != '/')
        return 0;
    cursor = path;
    while (*cursor) {
        while (*cursor == '/')
            ++cursor;
        if (!*cursor)
            break;
        const char *label = cursor;
        while (*cursor && *cursor != '/')
            ++cursor;
        size_t length = (size_t)(cursor - label);
        if ((length == 1 && label[0] == '.') ||
            (length == 2 && label[0] == '.' && label[1] == '.'))
            return 0;
    }
    return 1;
}

static void yk_title_copy(char *title, const char *text) {
    yk_copy_utf8(title, YK_STORE_TITLE_MAX, text, text ? strlen(text) : 0);
}

static void yk_pages_init(yk_pages *pages) {
    pages->items = NULL;
    pages->count = 0;
}

void yk_pages_free(yk_pages *pages) {
    size_t index;

    if (!pages)
        return;
    for (index = 0; index < pages->count; ++index) {
        free(pages->items[index].url);
        free(pages->items[index].title);
    }
    free(pages->items);
    pages->items = NULL;
    pages->count = 0;
}

void yk_tabs_free(yk_tabs *tabs) {
    size_t index;

    if (!tabs)
        return;
    for (index = 0; index < tabs->count; ++index) {
        free(tabs->items[index].url);
        free(tabs->items[index].title);
        free(tabs->items[index].preview);
    }
    free(tabs->items);
    tabs->items = NULL;
    tabs->count = 0;
    tabs->selected = 0;
}

void yk_site_entries_free(yk_site_entries *entries) {
    size_t index;

    if (!entries)
        return;
    for (index = 0; index < entries->count; ++index)
        free(entries->items[index].host);
    free(entries->items);
    entries->items = NULL;
    entries->count = 0;
}

static yk_status yk_read_schema(sqlite3 *db, int *version) {
    sqlite3_stmt *statement = NULL;
    int code = sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &statement, NULL);
    if (code != SQLITE_OK)
        return yk_error_code(code);
    code = sqlite3_step(statement);
    if (code == SQLITE_ROW)
        *version = sqlite3_column_int(statement, 0);
    else
        *version = -1;
    sqlite3_finalize(statement);
    return code == SQLITE_ROW ? YK_OK : yk_error_code(code);
}

static yk_status yk_execute(sqlite3 *db, const char *sql) {
    int code = sqlite3_exec(db, sql, NULL, NULL, NULL);
    return code == SQLITE_OK ? YK_OK : yk_error_code(code);
}

static yk_status yk_open_schema(sqlite3 *db) {
    int version;
    yk_status status = yk_read_schema(db, &version);

    if (status != YK_OK)
        return status;
    if (version == YK_SCHEMA_VERSION)
        return YK_OK;
    if (version != 0)
        return YK_ERR_CORRUPT;
    if (sqlite3_exec(db, kSchema, NULL, NULL, NULL) != SQLITE_OK)
        return yk_error_code(sqlite3_errcode(db));
    status = yk_read_schema(db, &version);
    if (status != YK_OK)
        return status;
    return version == YK_SCHEMA_VERSION ? YK_OK : YK_ERR_CORRUPT;
}

yk_status yk_store_open(const char *path, yk_store **out) {
    sqlite3 *db = NULL;
    yk_store *store;
    int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
    int code;

    if (!out)
        return YK_ERR_INVALID;
    *out = NULL;
    if (!path)
        return YK_ERR_INVALID;
    if (strcmp(path, ":memory:") != 0 && !yk_path_is_local_absolute(path))
        return YK_ERR_INVALID;
    code = sqlite3_open_v2(path, &db, flags, NULL);
    if (code != SQLITE_OK) {
        if (db)
            sqlite3_close(db);
        return yk_error_code(code);
    }
    sqlite3_busy_timeout(db, 250);
    yk_status status = yk_open_schema(db);
    if (status == YK_OK)
        status = yk_execute(db, "CREATE INDEX IF NOT EXISTS history_rank "
                                "ON history(visits DESC, last_visit_ms DESC, url ASC)");
    if (status != YK_OK) {
        sqlite3_close(db);
        return status;
    }
    store = calloc(1, sizeof(*store));
    if (!store) {
        sqlite3_close(db);
        return YK_ERR_NOMEM;
    }
    store->db = db;
    if (pthread_mutex_init(&store->lock, NULL) != 0) {
        free(store);
        sqlite3_close(db);
        return YK_ERR_IO;
    }
    *out = store;
    return YK_OK;
}

yk_status yk_store_close(yk_store *store) {
    int code;

    if (!store)
        return YK_ERR_INVALID;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    code = sqlite3_close(store->db);
    pthread_mutex_unlock(&store->lock);
    if (code != SQLITE_OK)
        return yk_error_code(code);
    pthread_mutex_destroy(&store->lock);
    free(store);
    return YK_OK;
}

static yk_status yk_step_done(sqlite3_stmt *statement) {
    int code = sqlite3_step(statement);
    sqlite3_finalize(statement);
    if (code != SQLITE_DONE)
        return yk_error_code(code);
    return YK_OK;
}

static sqlite3_stmt *yk_statement(sqlite3 *db, const char *sql, yk_status *status) {
    sqlite3_stmt *statement = NULL;
    int code = sqlite3_prepare_v2(db, sql, -1, &statement, NULL);
    if (code != SQLITE_OK) {
        *status = yk_error_code(code);
        return NULL;
    }
    *status = YK_OK;
    return statement;
}

static yk_status yk_history_add_locked(yk_store *store, const char *url,
                                       const char *title, int64_t at_ms) {
    char bounded_title[YK_STORE_TITLE_MAX];
    sqlite3_stmt *statement;
    sqlite3 *db = store->db;
    yk_status status;
    int code;
    int existing_visits = 0;
    int64_t visits = 1;
    int64_t excess;
    int64_t rows;

    if (!url || !url[0] || at_ms < 0)
        return YK_ERR_INVALID;
    if (strlen(url) >= YK_STORE_URL_MAX)
        return YK_ERR_INVALID;
    yk_title_copy(bounded_title, title);

    status = yk_execute(db, "BEGIN IMMEDIATE");
    if (status != YK_OK)
        return status;
    statement = yk_statement(db,
        "SELECT visits FROM history WHERE url = ?", &status);
    if (!statement) {
        yk_execute(db, "ROLLBACK");
        return status;
    }
    sqlite3_bind_text(statement, 1, url, -1, SQLITE_TRANSIENT);
    code = sqlite3_step(statement);
    if (code == SQLITE_ROW)
        existing_visits = sqlite3_column_int(statement, 0);
    sqlite3_finalize(statement);
    if (code != SQLITE_ROW && code != SQLITE_DONE) {
        yk_execute(db, "ROLLBACK");
        return yk_error_code(code);
    }
    if (code == SQLITE_ROW) {
        if (existing_visits >= INT32_MAX)
            visits = INT32_MAX;
        else if (existing_visits > 0)
            visits = (int64_t)existing_visits + 1;
    }
    if (bounded_title[0] == '\0' && code == SQLITE_ROW) {
        statement = yk_statement(db,
            "SELECT title FROM history WHERE url = ?", &status);
        if (!statement) {
            yk_execute(db, "ROLLBACK");
            return status;
        }
        sqlite3_bind_text(statement, 1, url, -1, SQLITE_TRANSIENT);
        if (sqlite3_step(statement) == SQLITE_ROW) {
            const unsigned char *old_title = sqlite3_column_text(statement, 0);
            if (old_title)
                yk_title_copy(bounded_title, (const char *)old_title);
        }
        sqlite3_finalize(statement);
    }

    statement = yk_statement(db,
        "INSERT OR REPLACE INTO history(url, title, last_visit_ms, visits)"
        " VALUES(?, ?, ?, ?)", &status);
    if (!statement) {
        yk_execute(db, "ROLLBACK");
        return status;
    }
    sqlite3_bind_text(statement, 1, url, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(statement, 2, bounded_title, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(statement, 3, at_ms);
    sqlite3_bind_int64(statement, 4, visits);
    status = yk_step_done(statement);
    if (status != YK_OK) {
        yk_execute(db, "ROLLBACK");
        return status;
    }

    statement = yk_statement(db, "SELECT COUNT(*) FROM history", &status);
    if (!statement) {
        yk_execute(db, "ROLLBACK");
        return status;
    }
    if (sqlite3_step(statement) != SQLITE_ROW) {
        sqlite3_finalize(statement);
        yk_execute(db, "ROLLBACK");
        return yk_error_code(sqlite3_errcode(db));
    }
    rows = sqlite3_column_int64(statement, 0);
    sqlite3_finalize(statement);
    excess = rows - YK_STORE_HISTORY_LIMIT;
    if (excess > 0) {
        statement = yk_statement(db,
            "DELETE FROM history WHERE url IN"
            " (SELECT url FROM history"
            " ORDER BY last_visit_ms ASC, url ASC LIMIT ?)", &status);
        if (!statement) {
            yk_execute(db, "ROLLBACK");
            return status;
        }
        sqlite3_bind_int64(statement, 1, excess);
        status = yk_step_done(statement);
        if (status != YK_OK) {
            yk_execute(db, "ROLLBACK");
            return status;
        }
    }
    status = yk_execute(db, "COMMIT");
    if (status != YK_OK)
        yk_execute(db, "ROLLBACK");
    return status;
}

static yk_status yk_page_read(sqlite3_stmt *statement, yk_page *page,
                              int url_column, int title_column,
                              int time_column, int visits_column) {
    const unsigned char *url = sqlite3_column_text(statement, url_column);
    int url_bytes = sqlite3_column_bytes(statement, url_column);
    const unsigned char *title;
    int title_bytes;
    char *copy;

    memset(page, 0, sizeof(*page));
    if (!url || url_bytes <= 0 || url_bytes >= YK_STORE_URL_MAX ||
        memchr(url, 0, (size_t)url_bytes))
        return YK_ERR_CORRUPT;
    copy = malloc((size_t)url_bytes + 1);
    if (!copy)
        return YK_ERR_NOMEM;
    memcpy(copy, url, (size_t)url_bytes);
    copy[url_bytes] = '\0';
    page->url = copy;
    page->title = calloc(1, YK_STORE_TITLE_MAX);
    if (!page->title) {
        free(page->url);
        page->url = NULL;
        return YK_ERR_NOMEM;
    }
    title = sqlite3_column_text(statement, title_column);
    title_bytes = sqlite3_column_bytes(statement, title_column);
    if (title && title_bytes > 0) {
        if (memchr(title, 0, (size_t)title_bytes)) {
            free(page->url);
            free(page->title);
            page->url = NULL;
            page->title = NULL;
            return YK_ERR_CORRUPT;
        }
        yk_copy_utf8(page->title, YK_STORE_TITLE_MAX,
                     (const char *)title, (size_t)title_bytes);
    }
    page->time_ms = sqlite3_column_int64(statement, time_column);
    page->visits = sqlite3_column_int64(statement, visits_column);
    return YK_OK;
}

static yk_status yk_pages_add(yk_pages *pages, yk_page *page) {
    yk_page *grown;

    if (pages->count >= SIZE_MAX / sizeof(*pages->items))
        return YK_ERR_NOMEM;
    grown = realloc(pages->items, (pages->count + 1) * sizeof(*pages->items));
    if (!grown)
        return YK_ERR_NOMEM;
    pages->items = grown;
    pages->items[pages->count++] = *page;
    memset(page, 0, sizeof(*page));
    return YK_OK;
}

static int yk_pages_has_url(const yk_pages *pages, const char *url) {
    for (size_t index = 0; index < pages->count; ++index) {
        if (strcmp(pages->items[index].url, url) == 0)
            return 1;
    }
    return 0;
}

yk_status yk_store_history_add(yk_store *store, const char *url,
                               const char *title, int64_t at_ms) {
    yk_status status;

    if (!store)
        return YK_ERR_INVALID;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    status = yk_history_add_locked(store, url, title, at_ms);
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_history_title(yk_store *store, const char *url,
                                 const char *title) {
    char bounded_title[YK_STORE_TITLE_MAX];
    sqlite3_stmt *statement;
    yk_status status;

    if (!store || !url || !url[0] || strlen(url) >= YK_STORE_URL_MAX)
        return YK_ERR_INVALID;
    yk_title_copy(bounded_title, title);
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "UPDATE history SET title = ?1 WHERE url = ?2 AND title <> ?1", &status);
    if (statement) {
        sqlite3_bind_text(statement, 1, bounded_title, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(statement, 2, url, -1, SQLITE_TRANSIENT);
        status = yk_step_done(statement);
    }
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_history_remove(yk_store *store, const char *url) {
    sqlite3_stmt *statement;
    yk_status status;

    if (!store || !url || !url[0] || strlen(url) >= YK_STORE_URL_MAX)
        return YK_ERR_INVALID;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "DELETE FROM history WHERE url = ?", &status);
    if (statement) {
        sqlite3_bind_text(statement, 1, url, -1, SQLITE_TRANSIENT);
        status = yk_step_done(statement);
    }
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_history_clear(yk_store *store) {
    yk_status status;

    if (!store)
        return YK_ERR_INVALID;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    status = yk_execute(store->db, "DELETE FROM history");
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_history_list(yk_store *store, size_t offset, size_t limit,
                                yk_pages *out) {
    sqlite3_stmt *statement;
    yk_status status;

    if (!store || !out)
        return YK_ERR_INVALID;
    yk_pages_init(out);
    if (limit > YK_STORE_HISTORY_LIMIT)
        limit = YK_STORE_HISTORY_LIMIT;
    if (limit == 0)
        return YK_OK;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "SELECT url, title, last_visit_ms, visits FROM history"
        " ORDER BY last_visit_ms DESC, url ASC LIMIT ? OFFSET ?", &status);
    if (statement) {
        int code;
        sqlite3_bind_int64(statement, 1, (sqlite3_int64)limit);
        sqlite3_bind_int64(statement, 2, (sqlite3_int64)offset);
        while ((code = sqlite3_step(statement)) == SQLITE_ROW) {
            yk_page page;
            status = yk_page_read(statement, &page, 0, 1, 2, 3);
            if (status == YK_OK)
                status = yk_pages_add(out, &page);
            if (status != YK_OK) {
                free(page.url);
                free(page.title);
                yk_pages_free(out);
                break;
            }
        }
        if (status == YK_OK && code != SQLITE_DONE)
            status = yk_error_code(code);
        sqlite3_finalize(statement);
    }
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_history_most_visited(yk_store *store, size_t limit,
                                        yk_pages *out) {
    sqlite3_stmt *statement;
    yk_status status;

    if (!store || !out)
        return YK_ERR_INVALID;
    yk_pages_init(out);
    if (limit > YK_STORE_HISTORY_LIMIT)
        limit = YK_STORE_HISTORY_LIMIT;
    if (limit == 0)
        return YK_OK;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "SELECT url, title, last_visit_ms, visits FROM history"
        " ORDER BY visits DESC, last_visit_ms DESC, url ASC", &status);
    if (statement) {
        int code;
        while (out->count < limit &&
               (code = sqlite3_step(statement)) == SQLITE_ROW) {
            yk_page page;
            char host[YK_HOST_MAX];
            char key[YK_HOST_MAX];
            int duplicate = 0;

            status = yk_page_read(statement, &page, 0, 1, 2, 3);
            if (status != YK_OK)
                break;
            if (!yk_url_is_web(page.url, 0) ||
                yk_url_host(page.url, 0, host, sizeof(host)) != 0 ||
                yk_host_key(host, 0, key, sizeof(key)) != 0) {
                free(page.url);
                free(page.title);
                continue;
            }
            for (size_t index = 0; index < out->count; ++index) {
                if (strcmp(out->items[index].url, page.url) == 0)
                    duplicate = 1;
            }
            if (!duplicate) {
                char seen[YK_HOST_MAX];
                for (size_t index = 0; index < out->count && !duplicate; ++index) {
                    if (yk_url_host(out->items[index].url, 0, host, sizeof(host)) == 0 &&
                        yk_host_key(host, 0, seen, sizeof(seen)) == 0 &&
                        strcmp(seen, key) == 0)
                        duplicate = 1;
                }
            }
            if (duplicate) {
                free(page.url);
                free(page.title);
                continue;
            }
            status = yk_pages_add(out, &page);
            if (status != YK_OK) {
                free(page.url);
                free(page.title);
                break;
            }
        }
        if (status == YK_OK && code != SQLITE_DONE)
            status = yk_error_code(code);
        sqlite3_finalize(statement);
    }
    if (status != YK_OK)
        yk_pages_free(out);
    pthread_mutex_unlock(&store->lock);
    return status;
}

static yk_status yk_bookmark_contains_locked(yk_store *store, const char *url, int *found) {
    yk_status status;
    sqlite3_stmt *statement = yk_statement(store->db,
        "SELECT 1 FROM bookmarks WHERE url = ?", &status);
    if (!statement)
        return status;
    int code = sqlite3_bind_text(statement, 1, url, -1, SQLITE_STATIC);
    if (code == SQLITE_OK)
        code = sqlite3_step(statement);
    sqlite3_finalize(statement);
    if (code != SQLITE_ROW && code != SQLITE_DONE)
        return yk_error_code(code);
    *found = code == SQLITE_ROW;
    return YK_OK;
}

yk_status yk_store_bookmark_contains(yk_store *store, const char *url, int *found) {
    if (!found)
        return YK_ERR_INVALID;
    *found = 0;
    if (!store || !url || !url[0] || strlen(url) >= YK_STORE_URL_MAX)
        return YK_ERR_INVALID;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    yk_status status = yk_bookmark_contains_locked(store, url, found);
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_bookmark_add(yk_store *store, const char *url,
                                const char *title, int64_t at_ms) {
    char bounded_title[YK_STORE_TITLE_MAX];
    sqlite3_stmt *statement;
    yk_status status;
    int64_t count;

    if (!store || !url || !url[0] || at_ms < 0 || strlen(url) >= YK_STORE_URL_MAX)
        return YK_ERR_INVALID;
    yk_title_copy(bounded_title, title);
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    status = yk_execute(store->db, "BEGIN IMMEDIATE");
    if (status != YK_OK) {
        pthread_mutex_unlock(&store->lock);
        return status;
    }
    int found = 0;
    status = yk_bookmark_contains_locked(store, url, &found);
    if (status != YK_OK || found) {
        if (status == YK_OK)
            status = yk_execute(store->db, "COMMIT");
        if (status != YK_OK)
            yk_execute(store->db, "ROLLBACK");
        pthread_mutex_unlock(&store->lock);
        return status;
    }
    statement = yk_statement(store->db,
        "SELECT COUNT(*) FROM bookmarks", &status);
    if (!statement) {
        yk_execute(store->db, "ROLLBACK");
        pthread_mutex_unlock(&store->lock);
        return status;
    }
    if (sqlite3_step(statement) != SQLITE_ROW) {
        sqlite3_finalize(statement);
        yk_execute(store->db, "ROLLBACK");
        pthread_mutex_unlock(&store->lock);
        return yk_error_code(sqlite3_errcode(store->db));
    }
    count = sqlite3_column_int64(statement, 0);
    sqlite3_finalize(statement);
    if (count >= YK_STORE_BOOKMARK_LIMIT) {
        yk_execute(store->db, "ROLLBACK");
        pthread_mutex_unlock(&store->lock);
        return YK_ERR_LIMIT;
    }
    statement = yk_statement(store->db,
        "INSERT INTO bookmarks(url, title, added_ms) VALUES(?, ?, ?)", &status);
    if (!statement) {
        yk_execute(store->db, "ROLLBACK");
        pthread_mutex_unlock(&store->lock);
        return status;
    }
    sqlite3_bind_text(statement, 1, url, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(statement, 2, bounded_title, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(statement, 3, at_ms);
    status = yk_step_done(statement);
    if (status == YK_OK)
        status = yk_execute(store->db, "COMMIT");
    if (status != YK_OK)
        yk_execute(store->db, "ROLLBACK");
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_bookmark_remove(yk_store *store, const char *url) {
    sqlite3_stmt *statement;
    yk_status status;

    if (!store || !url || !url[0] || strlen(url) >= YK_STORE_URL_MAX)
        return YK_ERR_INVALID;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "DELETE FROM bookmarks WHERE url = ?", &status);
    if (statement) {
        sqlite3_bind_text(statement, 1, url, -1, SQLITE_TRANSIENT);
        status = yk_step_done(statement);
    }
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_bookmark_clear(yk_store *store) {
    yk_status status;

    if (!store)
        return YK_ERR_INVALID;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    status = yk_execute(store->db, "DELETE FROM bookmarks");
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_bookmark_list(yk_store *store, size_t offset, size_t limit,
                                 yk_pages *out) {
    sqlite3_stmt *statement;
    yk_status status;

    if (!store || !out)
        return YK_ERR_INVALID;
    yk_pages_init(out);
    if (limit > YK_STORE_BOOKMARK_LIMIT)
        limit = YK_STORE_BOOKMARK_LIMIT;
    if (limit == 0)
        return YK_OK;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "SELECT url, title, added_ms, 0 FROM bookmarks"
        " ORDER BY added_ms DESC, url ASC LIMIT ? OFFSET ?", &status);
    if (statement) {
        int code;
        sqlite3_bind_int64(statement, 1, (sqlite3_int64)limit);
        sqlite3_bind_int64(statement, 2, (sqlite3_int64)offset);
        while ((code = sqlite3_step(statement)) == SQLITE_ROW) {
            yk_page page;
            status = yk_page_read(statement, &page, 0, 1, 2, 3);
            if (status == YK_OK)
                status = yk_pages_add(out, &page);
            if (status != YK_OK) {
                free(page.url);
                free(page.title);
                yk_pages_free(out);
                break;
            }
        }
        if (status == YK_OK && code != SQLITE_DONE)
            status = yk_error_code(code);
        sqlite3_finalize(statement);
    }
    pthread_mutex_unlock(&store->lock);
    return status;
}

static int yk_is_blank_url(const char *url) {
    return url[0] == '\0' || strcasecmp(url, "about:blank") == 0;
}

yk_status yk_store_closed_add(yk_store *store, const char *url,
                              const char *title, int64_t at_ms) {
    char bounded_title[YK_STORE_TITLE_MAX];
    sqlite3_stmt *statement;
    yk_status status;

    if (!store || !url || at_ms < 0 || yk_is_blank_url(url) ||
        strlen(url) >= YK_STORE_URL_MAX)
        return YK_ERR_INVALID;
    yk_title_copy(bounded_title, title);
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    status = yk_execute(store->db, "BEGIN IMMEDIATE");
    if (status != YK_OK) {
        pthread_mutex_unlock(&store->lock);
        return status;
    }
    statement = yk_statement(store->db,
        "INSERT OR REPLACE INTO closed(url, title, closed_ms) VALUES(?, ?, ?)",
        &status);
    if (!statement) {
        yk_execute(store->db, "ROLLBACK");
        pthread_mutex_unlock(&store->lock);
        return status;
    }
    sqlite3_bind_text(statement, 1, url, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(statement, 2, bounded_title, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(statement, 3, at_ms);
    status = yk_step_done(statement);
    if (status == YK_OK) {
        statement = yk_statement(store->db,
            "DELETE FROM closed WHERE url IN"
            " (SELECT url FROM closed ORDER BY closed_ms ASC, url ASC LIMIT ?)",
            &status);
        if (statement) {
            int64_t count;
            sqlite3_stmt *count_statement = yk_statement(store->db,
                "SELECT COUNT(*) FROM closed", &status);
            if (count_statement && sqlite3_step(count_statement) == SQLITE_ROW)
                count = sqlite3_column_int64(count_statement, 0);
            else
                count = 0;
            sqlite3_finalize(count_statement);
            if (count > YK_STORE_CLOSED_LIMIT) {
                sqlite3_bind_int64(statement, 1, count - YK_STORE_CLOSED_LIMIT);
                status = yk_step_done(statement);
            } else {
                sqlite3_finalize(statement);
                status = YK_OK;
            }
        }
    }
    if (status == YK_OK)
        status = yk_execute(store->db, "COMMIT");
    if (status != YK_OK)
        yk_execute(store->db, "ROLLBACK");
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_closed_remove(yk_store *store, const char *url) {
    sqlite3_stmt *statement;
    yk_status status;

    if (!store || !url || !url[0] || strlen(url) >= YK_STORE_URL_MAX)
        return YK_ERR_INVALID;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "DELETE FROM closed WHERE url = ?", &status);
    if (statement) {
        sqlite3_bind_text(statement, 1, url, -1, SQLITE_TRANSIENT);
        status = yk_step_done(statement);
    }
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_closed_clear(yk_store *store) {
    yk_status status;

    if (!store)
        return YK_ERR_INVALID;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    status = yk_execute(store->db, "DELETE FROM closed");
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_closed_list(yk_store *store, yk_pages *out) {
    sqlite3_stmt *statement;
    yk_status status;

    if (!store || !out)
        return YK_ERR_INVALID;
    yk_pages_init(out);
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "SELECT url, title, closed_ms, 0 FROM closed"
        " ORDER BY closed_ms DESC, url ASC LIMIT ?", &status);
    if (statement) {
        int code;
        sqlite3_bind_int64(statement, 1, YK_STORE_CLOSED_LIMIT);
        while ((code = sqlite3_step(statement)) == SQLITE_ROW) {
            yk_page page;
            status = yk_page_read(statement, &page, 0, 1, 2, 3);
            if (status == YK_OK)
                status = yk_pages_add(out, &page);
            if (status != YK_OK) {
                free(page.url);
                free(page.title);
                yk_pages_free(out);
                break;
            }
        }
        if (status == YK_OK && code != SQLITE_DONE)
            status = yk_error_code(code);
        sqlite3_finalize(statement);
    }
    pthread_mutex_unlock(&store->lock);
    return status;
}

static yk_status yk_tab_meta(sqlite3_stmt *put, sqlite3_stmt *remove, const char *key,
                             size_t group, const void *preview, size_t bytes) {
    sqlite3_stmt *statement = group || bytes ? put : remove;
    int code = sqlite3_bind_text(statement, 1, key, -1, SQLITE_TRANSIENT);
    if (code == SQLITE_OK && group)
        code = sqlite3_bind_int64(statement, 2, (sqlite3_int64)group);
    if (code == SQLITE_OK && bytes)
        code = sqlite3_bind_blob(statement, 2, preview, (int)bytes, SQLITE_STATIC);
    if (code == SQLITE_OK)
        code = sqlite3_step(statement);
    sqlite3_reset(statement);
    return code == SQLITE_DONE ? YK_OK : yk_error_code(code);
}

yk_status yk_store_tabs_save(yk_store *store, const yk_tab *tabs,
                             size_t count, size_t selected) {
    sqlite3_stmt *statement;
    yk_status status;

    if (!store || count > YK_STORE_TAB_LIMIT ||
        (count == 0 ? selected != 0 : selected >= count))
        return YK_ERR_INVALID;
    if (count && !tabs)
        return YK_ERR_INVALID;
    for (size_t index = 0; index < count; ++index) {
        if (tabs[index].preview_size > YK_STORE_PREVIEW_MAX ||
            (tabs[index].preview_size && !tabs[index].preview))
            return YK_ERR_INVALID;
        if (tabs[index].group_id > YK_STORE_TAB_LIMIT || !tabs[index].url || strlen(tabs[index].url) >= YK_STORE_URL_MAX)
            return YK_ERR_INVALID;
    }
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    status = yk_execute(store->db, "BEGIN IMMEDIATE");
    if (status != YK_OK) {
        pthread_mutex_unlock(&store->lock);
        return status;
    }
    statement = yk_statement(store->db, "DELETE FROM tabs WHERE position >= ?", &status);
    if (statement) {
        sqlite3_bind_int64(statement, 1, (sqlite3_int64)count);
        status = yk_step_done(statement);
    }
    if (status == YK_OK) {
        statement = yk_statement(store->db,
            "DELETE FROM meta WHERE (name GLOB 'tabs.group.*' AND CAST(substr(name,12) AS INTEGER)>=?1)"
            " OR (name GLOB 'tabs.preview.*' AND CAST(substr(name,14) AS INTEGER)>=?1)", &status);
        if (statement) {
            sqlite3_bind_int64(statement, 1, (sqlite3_int64)count);
            status = yk_step_done(statement);
        }
    }

    /* Keep unchanged JPEGs out of the rollback journal, including on old SQLite without UPSERT. */
    sqlite3_stmt *row = NULL;
    sqlite3_stmt *put = NULL;
    sqlite3_stmt *remove = NULL;
    if (status == YK_OK)
        row = yk_statement(store->db,
            "INSERT OR REPLACE INTO tabs(position,url,title) SELECT ?1,?2,?3 WHERE NOT EXISTS "
            "(SELECT 1 FROM tabs WHERE position=?1 AND url=?2 AND title=?3)", &status);
    if (status == YK_OK)
        put = yk_statement(store->db,
            "INSERT OR REPLACE INTO meta(name,value) SELECT ?1,?2 WHERE NOT EXISTS "
            "(SELECT 1 FROM meta WHERE name=?1 AND value=?2)", &status);
    if (status == YK_OK)
        remove = yk_statement(store->db, "DELETE FROM meta WHERE name=?", &status);

    for (size_t index = 0; status == YK_OK && index < count; ++index) {
        const yk_tab *tab = &tabs[index];
        char title[YK_STORE_TITLE_MAX];
        yk_title_copy(title, tab->title);
        int code = sqlite3_bind_int64(row, 1, (sqlite3_int64)index);
        if (code == SQLITE_OK)
            code = sqlite3_bind_text(row, 2, tab->url, -1, SQLITE_STATIC);
        if (code == SQLITE_OK)
            code = sqlite3_bind_text(row, 3, title, -1, SQLITE_TRANSIENT);
        if (code == SQLITE_OK)
            code = sqlite3_step(row);
        sqlite3_reset(row);
        if (code != SQLITE_DONE) {
            status = yk_error_code(code);
            break;
        }
        char key[48];
        snprintf(key, sizeof(key), "tabs.group.%lu", (unsigned long)index);
        status = yk_tab_meta(put, remove, key, tab->group_id, NULL, 0);
        if (status == YK_OK) {
            snprintf(key, sizeof(key), "tabs.preview.%lu", (unsigned long)index);
            status = yk_tab_meta(put, remove, key, 0, tab->preview,
                                 tab->url[0] ? tab->preview_size : 0);
        }
    }
    if (status == YK_OK) {
        int code = sqlite3_bind_text(put, 1, "tabs.selected", -1, SQLITE_STATIC);
        if (code == SQLITE_OK)
            code = sqlite3_bind_int64(put, 2, (sqlite3_int64)selected);
        if (code == SQLITE_OK)
            code = sqlite3_step(put);
        if (code != SQLITE_DONE)
            status = yk_error_code(code);
    }
    sqlite3_finalize(remove);
    sqlite3_finalize(put);
    sqlite3_finalize(row);
    if (status == YK_OK)
        status = yk_execute(store->db, "COMMIT");
    if (status != YK_OK)
        yk_execute(store->db, "ROLLBACK");
    pthread_mutex_unlock(&store->lock);
    return status;
}


static yk_status yk_tab_read(sqlite3_stmt *statement, yk_tab *tab) {
    const unsigned char *url = sqlite3_column_text(statement, 0);
    int url_bytes = sqlite3_column_bytes(statement, 0);
    const unsigned char *title = sqlite3_column_text(statement, 1);
    int title_bytes = sqlite3_column_bytes(statement, 1);
    char *url_copy;
    char *title_copy;

    memset(tab, 0, sizeof(*tab));
    sqlite3_int64 group = sqlite3_column_int64(statement, 2);
    if (group > 0 && group <= YK_STORE_TAB_LIMIT)
        tab->group_id = (unsigned)group;
    if (!url || url_bytes < 0 || url_bytes >= YK_STORE_URL_MAX ||
        memchr(url, 0, (size_t)url_bytes))
        return YK_ERR_CORRUPT;
    url_copy = malloc((size_t)url_bytes + 1);
    if (!url_copy)
        return YK_ERR_NOMEM;
    memcpy(url_copy, url, (size_t)url_bytes);
    url_copy[url_bytes] = '\0';
    title_copy = calloc(1, YK_STORE_TITLE_MAX);
    if (!title_copy) {
        free(url_copy);
        return YK_ERR_NOMEM;
    }
    if (title && title_bytes > 0) {
        if (memchr(title, 0, (size_t)title_bytes)) {
            free(url_copy);
            free(title_copy);
            return YK_ERR_CORRUPT;
        }
        yk_copy_utf8(title_copy, YK_STORE_TITLE_MAX,
                     (const char *)title, (size_t)title_bytes);
    }
    int bytes = sqlite3_column_bytes(statement, 3);
    if (url_bytes && bytes > 0 && bytes <= YK_STORE_PREVIEW_MAX &&
        sqlite3_column_type(statement, 3) == SQLITE_BLOB) {
        const void *preview = sqlite3_column_blob(statement, 3);
        if (!preview || !(tab->preview = malloc((size_t)bytes))) {
            free(url_copy);
            free(title_copy);
            return YK_ERR_NOMEM;
        }
        memcpy(tab->preview, preview, (size_t)bytes);
        tab->preview_size = (size_t)bytes;
    }
    tab->url = url_copy;
    tab->title = title_copy;
    return YK_OK;
}

yk_status yk_store_tabs_load(yk_store *store, yk_tabs *out) {
    sqlite3_stmt *statement;
    yk_status status = YK_OK;
    int64_t selected = 0;

    if (!store || !out)
        return YK_ERR_INVALID;
    memset(out, 0, sizeof(*out));
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "SELECT url, title, meta.value, preview.value FROM tabs LEFT JOIN meta "
        "ON meta.name = ('tabs.group.' || tabs.position) LEFT JOIN meta AS preview "
        "ON preview.name = ('tabs.preview.' || tabs.position) ORDER BY position ASC LIMIT ?", &status);
    if (statement) {
        sqlite3_bind_int64(statement, 1, YK_STORE_TAB_LIMIT + 1);
        int code;
        while ((code = sqlite3_step(statement)) == SQLITE_ROW) {
            yk_tab tab;
            yk_tab *grown;

            if (out->count >= YK_STORE_TAB_LIMIT) {
                status = YK_ERR_CORRUPT;
                break;
            }
            status = yk_tab_read(statement, &tab);
            if (status != YK_OK)
                break;
            grown = realloc(out->items, (out->count + 1) * sizeof(*out->items));
            if (!grown) {
                free(tab.url);
                free(tab.title);
                free(tab.preview);
                status = YK_ERR_NOMEM;
                break;
            }
            out->items = grown;
            out->items[out->count++] = tab;
        }
        if (status == YK_OK && code != SQLITE_DONE)
            status = yk_error_code(code);
        sqlite3_finalize(statement);
    }
    if (status == YK_OK) {
        statement = yk_statement(store->db,
            "SELECT value FROM meta WHERE name = 'tabs.selected'", &status);
        if (statement) {
            if (sqlite3_step(statement) == SQLITE_ROW) {
                const unsigned char *text = sqlite3_column_text(statement, 0);
                if (text)
                    selected = strtoll((const char *)text, NULL, 10);
            }
            sqlite3_finalize(statement);
        }
    }
    if (status != YK_OK) {
        yk_tabs_free(out);
        pthread_mutex_unlock(&store->lock);
        return status;
    }
    if (selected < 0 || (out->count && (size_t)selected >= out->count))
        selected = out->count ? (int64_t)out->count - 1 : 0;
    out->selected = (size_t)selected;
    pthread_mutex_unlock(&store->lock);
    return YK_OK;
}

static yk_status yk_meta_get_locked(yk_store *store, const char *name,
                                    int64_t *value, int *found) {
    sqlite3_stmt *statement;
    yk_status status;

    *found = 0;
    statement = yk_statement(store->db,
        "SELECT value FROM meta WHERE name = ?", &status);
    if (!statement)
        return status;
    sqlite3_bind_text(statement, 1, name, -1, SQLITE_TRANSIENT);
    if (sqlite3_step(statement) == SQLITE_ROW) {
        const unsigned char *text = sqlite3_column_text(statement, 0);
        *value = text ? strtoll((const char *)text, NULL, 10) : 0;
        *found = 1;
    }
    sqlite3_finalize(statement);
    return YK_OK;
}

yk_status yk_store_run_check(yk_store *store, int *interrupted) {
    yk_status status;
    int64_t value = 0;
    int found = 0;

    if (!store || !interrupted)
        return YK_ERR_INVALID;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    status = yk_meta_get_locked(store, "run.started_ms", &value, &found);
    pthread_mutex_unlock(&store->lock);
    if (status == YK_OK)
        *interrupted = found;
    return status;
}

yk_status yk_store_run_begin(yk_store *store, int64_t at_ms) {
    sqlite3_stmt *statement;
    yk_status status;
    char text[32];

    if (!store || at_ms < 0)
        return YK_ERR_INVALID;
    snprintf(text, sizeof(text), "%lld", (long long)at_ms);
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "INSERT OR REPLACE INTO meta(name, value) VALUES('run.started_ms', ?)",
        &status);
    if (statement) {
        sqlite3_bind_text(statement, 1, text, -1, SQLITE_TRANSIENT);
        status = yk_step_done(statement);
    }
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_run_stable(yk_store *store) {
    sqlite3_stmt *statement;
    yk_status status;

    if (!store)
        return YK_ERR_INVALID;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "DELETE FROM meta WHERE name = 'run.started_ms'", &status);
    if (statement)
        status = yk_step_done(statement);
    pthread_mutex_unlock(&store->lock);
    return status;
}

static yk_status yk_site_key_host(const char *host, char *key, size_t capacity) {
    if (!host)
        return YK_ERR_INVALID;
    return yk_host_key(host, 0, key, capacity) == 0 ? YK_OK : YK_ERR_INVALID;
}

yk_status yk_store_site_get(yk_store *store, const char *host,
                            yk_site_key key, int *value, int *found) {
    char host_key[YK_HOST_MAX];
    sqlite3_stmt *statement;
    yk_status status;
    int code;

    if (!store || !value || !found || !host)
        return YK_ERR_INVALID;
    *value = 0;
    *found = 0;
    if (key < YK_SITE_DESKTOP || key > YK_SITE_CERT)
        return YK_ERR_INVALID;
    status = yk_site_key_host(host, host_key, sizeof(host_key));
    if (status != YK_OK)
        return status;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "SELECT value FROM sites WHERE host = ? AND kind = ?", &status);
    if (statement) {
        sqlite3_bind_text(statement, 1, host_key, -1, SQLITE_TRANSIENT);
        sqlite3_bind_int(statement, 2, (int)key);
        code = sqlite3_step(statement);
        if (code == SQLITE_ROW) {
            *value = sqlite3_column_int(statement, 0);
            *found = 1;
        } else if (code != SQLITE_DONE) {
            status = yk_error_code(code);
        }
        sqlite3_finalize(statement);
    }
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_site_set(yk_store *store, const char *host,
                            yk_site_key key, int value, int64_t at_ms) {
    char host_key[YK_HOST_MAX];
    sqlite3_stmt *statement;
    yk_status status;

    if (!store || !host || at_ms < 0 || (value != 0 && value != 1))
        return YK_ERR_INVALID;
    if (key < YK_SITE_DESKTOP || key > YK_SITE_CERT)
        return YK_ERR_INVALID;
    status = yk_site_key_host(host, host_key, sizeof(host_key));
    if (status != YK_OK)
        return status;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "INSERT OR REPLACE INTO sites(host, kind, value, changed_ms)"
        " VALUES(?, ?, ?, ?)", &status);
    if (statement) {
        sqlite3_bind_text(statement, 1, host_key, -1, SQLITE_TRANSIENT);
        sqlite3_bind_int(statement, 2, (int)key);
        sqlite3_bind_int(statement, 3, value);
        sqlite3_bind_int64(statement, 4, at_ms);
        status = yk_step_done(statement);
    }
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_site_remove(yk_store *store, const char *host,
                               yk_site_key key) {
    char host_key[YK_HOST_MAX];
    sqlite3_stmt *statement;
    yk_status status;

    if (!store || !host || key < YK_SITE_DESKTOP || key > YK_SITE_CERT)
        return YK_ERR_INVALID;
    status = yk_site_key_host(host, host_key, sizeof(host_key));
    if (status != YK_OK)
        return status;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "DELETE FROM sites WHERE host = ? AND kind = ?", &status);
    if (statement) {
        sqlite3_bind_text(statement, 1, host_key, -1, SQLITE_TRANSIENT);
        sqlite3_bind_int(statement, 2, (int)key);
        status = yk_step_done(statement);
    }
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_site_list(yk_store *store, yk_site_key key,
                             yk_site_entries *out) {
    sqlite3_stmt *statement;
    yk_status status;

    if (!store || !out || key < YK_SITE_DESKTOP || key > YK_SITE_CERT)
        return YK_ERR_INVALID;
    memset(out, 0, sizeof(*out));
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    statement = yk_statement(store->db,
        "SELECT host, value FROM sites WHERE kind = ?"
        " ORDER BY changed_ms DESC, host ASC", &status);
    if (statement) {
        int code;
        sqlite3_bind_int(statement, 1, (int)key);
        while ((code = sqlite3_step(statement)) == SQLITE_ROW) {
            const unsigned char *host = sqlite3_column_text(statement, 0);
            int host_bytes = sqlite3_column_bytes(statement, 0);
            yk_site_entry entry;
            yk_site_entry *grown;

            if (!host || host_bytes <= 0 || host_bytes >= YK_HOST_MAX) {
                status = YK_ERR_CORRUPT;
                break;
            }
            entry.host = malloc((size_t)host_bytes + 1);
            if (!entry.host) {
                status = YK_ERR_NOMEM;
                break;
            }
            memcpy(entry.host, host, (size_t)host_bytes);
            entry.host[host_bytes] = '\0';
            entry.value = sqlite3_column_int(statement, 1);
            grown = realloc(out->items, (out->count + 1) * sizeof(*out->items));
            if (!grown) {
                free(entry.host);
                status = YK_ERR_NOMEM;
                break;
            }
            out->items = grown;
            out->items[out->count++] = entry;
        }
        if (status == YK_OK && code != SQLITE_DONE)
            status = yk_error_code(code);
        sqlite3_finalize(statement);
    }
    if (status != YK_OK)
        yk_site_entries_free(out);
    pthread_mutex_unlock(&store->lock);
    return status;
}

static int yk_contains_ascii(const char *text, const char *query) {
    size_t query_length;
    size_t text_length;
    size_t offset;

    if (!query || !query[0])
        return 1;
    if (!text)
        return 0;
    query_length = strlen(query);
    text_length = strlen(text);
    if (query_length > text_length)
        return 0;
    for (offset = 0; offset + query_length <= text_length; ++offset) {
        size_t index;
        for (index = 0; index < query_length; ++index) {
            unsigned char left = (unsigned char)text[offset + index];
            unsigned char right = (unsigned char)query[index];
            if (left >= 'A' && left <= 'Z')
                left += 'a' - 'A';
            if (right >= 'A' && right <= 'Z')
                right += 'a' - 'A';
            if (left != right)
                break;
        }
        if (index == query_length)
            return 1;
    }
    return 0;
}

static yk_status yk_suggest_scan(yk_store *store, const char *sql,
                                 const char *query, size_t limit,
                                 yk_pages *out, yk_cancel_check cancelled, void *context) {
    sqlite3_stmt *statement;
    yk_status status;
    int code = SQLITE_DONE;
    unsigned scanned = 0;

    statement = yk_statement(store->db, sql, &status);
    if (!statement)
        return status;
    while (out->count < limit && (code = sqlite3_step(statement)) == SQLITE_ROW) {
        if (cancelled && (scanned++ % 32 == 0) && cancelled(context)) {
            sqlite3_finalize(statement);
            return YK_ERR_BUSY;
        }
        const char *url = (const char *)sqlite3_column_text(statement, 0);
        int url_bytes = sqlite3_column_bytes(statement, 0);
        const char *title = (const char *)sqlite3_column_text(statement, 1);
        int title_bytes = sqlite3_column_bytes(statement, 1);
        if (!url || url_bytes <= 0 || url_bytes >= YK_STORE_URL_MAX ||
            memchr(url, 0, (size_t)url_bytes) ||
            (title && memchr(title, 0, (size_t)title_bytes))) {
            sqlite3_finalize(statement);
            return YK_ERR_CORRUPT;
        }
        if (title_bytes < YK_STORE_TITLE_MAX &&
            (!yk_contains_ascii(url, query) && !yk_contains_ascii(title, query)))
            continue;
        if (yk_pages_has_url(out, url))
            continue;
        yk_page page;
        status = yk_page_read(statement, &page, 0, 1, 2, 3);
        if (status != YK_OK) {
            sqlite3_finalize(statement);
            return status;
        }
        if (title_bytes >= YK_STORE_TITLE_MAX && !yk_contains_ascii(page.url, query) &&
            !yk_contains_ascii(page.title, query)) {
            free(page.url);
            free(page.title);
            continue;
        }
        status = yk_pages_add(out, &page);
        if (status != YK_OK) {
            free(page.url);
            free(page.title);
            sqlite3_finalize(statement);
            return status;
        }
    }
    sqlite3_finalize(statement);
    return code == SQLITE_ROW || code == SQLITE_DONE ? YK_OK : yk_error_code(code);
}

yk_status yk_store_suggest_until(yk_store *store, const char *query, size_t limit,
                                 yk_pages *out, yk_cancel_check cancelled, void *context) {
    yk_status status;

    if (!store || !out)
        return YK_ERR_INVALID;
    yk_pages_init(out);
    if (!query)
        query = "";
    if (limit > 64)
        limit = 64;
    if (limit == 0)
        return YK_OK;
    if (pthread_mutex_lock(&store->lock) != 0)
        return YK_ERR_BUSY;
    status = yk_suggest_scan(store,
        "SELECT url, title, added_ms, 0 FROM bookmarks"
        " ORDER BY added_ms DESC, url ASC", query, limit, out, cancelled, context);
    if (status == YK_OK && out->count < limit) {
        status = yk_suggest_scan(store,
            "SELECT url, title, last_visit_ms, visits FROM history"
            " ORDER BY visits DESC, last_visit_ms DESC, url ASC",
            query, limit, out, cancelled, context);
    }
    if (status != YK_OK)
        yk_pages_free(out);
    pthread_mutex_unlock(&store->lock);
    return status;
}

yk_status yk_store_suggest(yk_store *store, const char *query, size_t limit,
                           yk_pages *out) {
    return yk_store_suggest_until(store, query, limit, out, NULL, NULL);
}
