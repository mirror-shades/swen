// A fixed-size, plain-text terminal. Swen sees one text node per row.
#define _GNU_SOURCE
#include <endian.h>
#include <err.h>
#include <errno.h>
#include <ghostty/vt.h>
#include <poll.h>
#include <pty.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

enum { COLS = 80, ROWS = 24, CW = 9, CH = 17, CURSOR = ROWS + 1 };
enum { HELLO = 1, OPEN, BATCH, WELCOME = 101, REJECTED, SHOWN, EVENT };
static GhosttyTerminal vt;
static GhosttyRenderState state;
static GhosttyRenderStateRowIterator rows;
static int swen, master;
static bool scroll_text;
// Swen has a batch that it has not yet reported as shown.
static bool in_flight;

#define VT(call)                                                                                   \
    do {                                                                                           \
        GhosttyResult r = (call);                                                                  \
        if (r != GHOSTTY_SUCCESS)                                                                  \
            errx(1, "%s: %d", #call, r);                                                           \
    } while (0)

static void send_all(int fd, const void *buf, size_t len) {
    const uint8_t *p = buf;
    while (len) {
        ssize_t n = write(fd, p, len);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            err(1, "write");
        p += n;
        len -= n;
    }
}

static void reply(GhosttyTerminal t, void *data, const uint8_t *s, size_t n) {
    (void)t;
    (void)data;
    send_all(master, s, n);
}

// Swen protocol v4, little endian. Only fixed markup goes through the parser.
static uint8_t msg[8192];
static size_t used;
static void put(const void *src, size_t n) {
    if (n > sizeof(msg) - used)
        errx(1, "message too long");
    memcpy(msg + used, src, n);
    used += n;
}
static void word(uint32_t v) {
    v = htole32(v);
    put(&v, 4);
}
static void number(double v) {
    uint64_t bits;
    memcpy(&bits, &v, 8);
    bits = htole64(bits);
    put(&bits, 8);
}
static void text(const char *s, size_t n) {
    word(n);
    put(s, n);
}
static void begin(int kind) {
    used = 4;
    word(kind);
}
static void finish(void) {
    uint32_t len = htole32(used - 8);
    memcpy(msg, &len, 4);
    send_all(swen, msg, used);
}

static void connect_swen(void) {
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    const char *path = getenv("SWEN_SOCKET"), *dir = getenv("XDG_RUNTIME_DIR");
    if (!path && !dir)
        errx(1, "set SWEN_SOCKET or XDG_RUNTIME_DIR");
    int n = snprintf(addr.sun_path, sizeof(addr.sun_path), path ? "%s" : "%s/swen-0",
                     path ? path : dir);
    if (n <= 0 || (size_t)n >= sizeof(addr.sun_path))
        errx(1, "invalid socket path");
    swen = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (swen < 0 || connect(swen, (struct sockaddr *)&addr, sizeof(addr)))
        err(1, "connect to Swen");
    begin(HELLO);
    word(scroll_text ? 4 : 3);
    text("terminal", 8);
    finish();
    char *markup = NULL;
    size_t len = 0;
    FILE *f = open_memstream(&markup, &len);
    if (!f)
        err(1, "markup");
    fprintf(f, "app { id 0 size (%d,%d) events (keys) background (40,44,52,255) nodes [ ",
            COLS * CW, ROWS * CH);
    for (int y = 0; y < ROWS; y++)
        fprintf(f, "text { id %d position (0,%d) text_size 15 color (255,255,255,255) body \"\" } ",
                y + 1, y * CH);
    fprintf(f, "rect { id %d position (0,0) size (2,%d) background (210,220,255,255) } ] }", CURSOR,
            CH);
    if (fclose(f))
        err(1, "markup");
    begin(OPEN);
    text(markup, len);
    finish();
    free(markup);
}

static void render(void) {
    static char previous[ROWS][COLS], current[ROWS][COLS];
    static size_t lengths[ROWS];
    // The cells behind each row of text. Equal cells have equal codepoints, so
    // only the others need a call into the library.
    static GhosttyCell seen[ROWS][COLS];
    static bool started;
    if (!started)
        memset(seen, 0xff, sizeof(seen));
    started = true;
    uint32_t changed = 0;
    static uint32_t batch;
    static bool visible = true;
    static uint16_t cx, cy;
    VT(ghostty_render_state_update(state, vt));
    VT(ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &rows));
    begin(BATCH);
    word(batch);
    uint16_t y;
    while (ghostty_render_state_row_iterator_next_dirty(rows, &y)) {
        GhosttyCellsView cells;
        VT(ghostty_render_state_row_get(rows, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS_RAW, &cells));
        if (y >= ROWS || cells.len != COLS)
            errx(1, "unexpected viewport");
        char *line = current[y];
        if (!memcmp(cells.ptr, seen[y], sizeof(seen[y])))
            continue;
        // Rows come from top to bottom, so the one below is still the old one.
        if (y + 1 < ROWS && !memcmp(cells.ptr, seen[y + 1], sizeof(seen[y]))) {
            memcpy(line, previous[y + 1], COLS);
            lengths[y] = lengths[y + 1];
        } else {
            size_t len = 0;
            for (int x = 0; x < COLS; x++) {
                if (cells.ptr[x] != seen[y][x]) {
                    uint32_t cp;
                    VT(ghostty_cell_get(cells.ptr[x], GHOSTTY_CELL_DATA_CODEPOINT, &cp));
                    line[x] = cp == 0 ? ' ' : cp >= 32 && cp < 127 ? (char)cp : '?';
                } else if (!line[x])
                    line[x] = ' ';
                if (line[x] != ' ')
                    len = x + 1;
            }
            // Canonicalize blank cells so initially empty and erased rows agree.
            memset(line + len, 0, COLS - len);
            lengths[y] = len;
        }
        memcpy(seen[y], cells.ptr, sizeof(seen[y]));
        if (memcmp(previous[y], line, COLS))
            changed |= 1u << y;
    }
    // Compare the actual displayed bytes. A scroll mixed with edits, or a
    // multi-line jump in one PTY read, still gets ordinary SetText patches.
    if (scroll_text && (changed & (changed - 1)) &&
        !memcmp(current, previous + 1, (ROWS - 1) * COLS)) {
        word(12); // ScrollText(first sibling, bottom text, row count)
        word(1);
        text(current[ROWS - 1], lengths[ROWS - 1]);
        word(ROWS);
    } else {
        for (int row = 0; row < ROWS; row++) {
            if (!(changed & (1u << row)))
                continue;
            word(1);
            word(row + 1);
            text(current[row], lengths[row]);
        }
    }
    if (changed)
        memcpy(previous, current, sizeof(current));
    bool show, position;
    VT(ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR_VISIBLE, &show));
    VT(ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_HAS_VALUE,
                                &position));
    show &= position;
    if (visible != show) {
        visible = show;
        word(7);
        word(CURSOR);
        word(show);
    }
    if (show) {
        uint16_t x, row;
        VT(ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_X, &x));
        VT(ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_Y, &row));
        if (cx != x || cy != row) {
            cx = x;
            cy = row;
            word(4);
            word(CURSOR);
            number(x * CW);
            number(row * CH);
        }
    }
    if (used > 12) {
        finish();
        in_flight = true;
        batch = (batch + 1) & INT32_MAX;
    }
    VT(ghostty_render_state_clean(state));
}

// Only the top-level app subscribes, always with numeric id 0.
static bool input(void) {
    uint32_t header[2], body[2048];
    if (recv(swen, header, 8, MSG_WAITALL) != 8)
        return false;
    size_t n = le32toh(header[0]);
    if (n > sizeof(body) || recv(swen, body, n, MSG_WAITALL) != (ssize_t)n)
        errx(1, "bad Swen message");
    if (le32toh(header[1]) == REJECTED) {
        if (n >= 8)
            fprintf(stderr, "Swen rejected: %.*s\n", (int)n - 8, (char *)(body + 2));
        exit(1);
    }
    if (le32toh(header[1]) == SHOWN)
        in_flight = false;
    if (le32toh(header[1]) != EVENT || n < 12 || body[1] != 0)
        return true;
    if (le32toh(body[0]) == 7 && le32toh(body[2]) == n - 12)
        send_all(master, body + 3, n - 12);
    if (le32toh(body[0]) == 6 && n == 24 && body[5]) {
        uint32_t key = le32toh(body[3]);
        if ((le32toh(body[4]) & 2) && key >= 'a' && key <= 'z') {
            char c = key - 'a' + 1;
            send_all(master, &c, 1);
        } else if (key == 8 || key == 9 || key == 13 || key == 27) {
            char c = key == 8 ? 127 : key;
            send_all(master, &c, 1);
        } else if (key >= 1073741903 && key <= 1073741906) {
            char arrow[] = "\033[C";
            arrow[2] = "CDBA"[key - 1073741903];
            send_all(master, arrow, 3);
        }
    }
    return true;
}

int main(int argc, char **argv) {
    scroll_text = !getenv("SWEN_TERMINAL_SET_TEXT");
    connect_swen();
    struct winsize size = {ROWS, COLS, COLS * CW, ROWS * CH};
    pid_t child = forkpty(&master, NULL, NULL, &size);
    if (child < 0)
        err(1, "forkpty");
    if (!child) {
        setenv("TERM", "xterm", 1);
        if (argc > 1)
            execvp(argv[1], argv + 1);
        else
            execl("/bin/sh", "sh", NULL);
        err(127, "exec");
    }
    VT(ghostty_terminal_new(NULL, &vt, COLS, ROWS));
    VT(ghostty_terminal_set(vt, GHOSTTY_TERMINAL_OPT_WRITE_PTY, reply));
    VT(ghostty_render_state_new(NULL, &state));
    VT(ghostty_render_state_row_iterator_new(NULL, &rows));
    struct pollfd fds[] = {{master, POLLIN, 0}, {swen, POLLIN, 0}};
    // Bytes the terminal has taken since the last render.
    size_t unseen = 0;
    for (;;) {
        // Swen draws once per refresh. Output that comes before the last batch is
        // on the screen only goes to the terminal, and the next batch has it all.
        bool due = unseen && !in_flight;
        if (poll(fds, 2, due ? 0 : -1) < 0) {
            if (errno == EINTR)
                continue;
            err(1, "poll");
        }
        // One read gives 4 KB at most. A large redraw should not appear in parts,
        // but a program that never pauses must not hold up the screen either.
        if (due && (!fds[0].revents || unseen >= 65536)) {
            render();
            unseen = 0;
        }
        if (fds[1].revents && !input())
            break;
        if (fds[0].revents) {
            uint8_t buf[16384];
            ssize_t n = read(master, buf, sizeof(buf));
            if (n < 0 && errno == EINTR)
                continue;
            if (n < 0 && errno != EIO)
                err(1, "pty");
            if (n <= 0)
                break;
            ghostty_terminal_vt_write(vt, buf, n);
            unseen += n;
        }
    }
    close(master);
    close(swen);
    ghostty_render_state_row_iterator_free(rows);
    ghostty_render_state_free(state);
    ghostty_terminal_free(vt);
    int status;
    if (waitpid(child, &status, 0) < 0)
        err(1, "child");
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
