// The comparison interface in GTK 4. See run.py for what each part does.
#include <gtk/gtk.h>
#include <stdlib.h>

static int count, step, total, frames;
static gboolean painted = TRUE, all;
static GtkWidget *window, **cells;

static void mark(const char *what) { printf("%s %d\n", what, frames); fflush(stdout); }

static void after_paint(GdkFrameClock *c, gpointer d) { (void)c; (void)d; if (!painted) { painted = TRUE; frames++; } }

static gboolean quit(gpointer app) { g_application_quit(app); return FALSE; }

static gboolean change(gpointer app);

static gboolean start(gpointer app) {
    step = frames = 0;
    total = all ? 10 : 120;
    mark(all ? "all-start" : "one-start");
    g_timeout_add(all ? 33 : 16, change, app);
    return FALSE;
}

static gboolean change(gpointer app) {
    if (!painted) return TRUE;
    if (step == total) {
        mark(all ? "all-end" : "one-end");
        if (all) { g_timeout_add(200, quit, app); return FALSE; }
        all = TRUE;
        g_timeout_add(200, start, app);
        return FALSE;
    }
    painted = FALSE;
    if (all) {
        char name[8];
        for (int i = 0; i < count; i++) {
            g_snprintf(name, sizeof name, "c%d", (i + step + 1) % 16);
            const char *classes[] = { name, NULL };
            gtk_widget_set_css_classes(cells[i], classes);
        }
    } else {
        char text[16];
        g_snprintf(text, sizeof text, "n %d", 1000 + step);
        gtk_label_set_text(GTK_LABEL(cells[step * 7 % (count < 500 ? count : 500)]), text);
    }
    step++;
    return TRUE;
}

static gboolean idle_begin(gpointer app) { mark("ready"); g_timeout_add(1000, start, app); return FALSE; }

static void activate(GtkApplication *app, gpointer d) {
    (void)d;
    GString *css = g_string_new("label { font: 12px sans-serif; color: white; } window { background: #28323c; }");
    for (int i = 0; i < 16; i++) g_string_append_printf(css, ".c%d { background: rgb(%d,90,120); }", i, i * 12);
    GtkCssProvider *p = gtk_css_provider_new();
    gtk_css_provider_load_from_string(p, css->str);
    gtk_style_context_add_provider_for_display(gdk_display_get_default(), GTK_STYLE_PROVIDER(p), 800);

    window = gtk_application_window_new(app);
    gtk_window_set_decorated(GTK_WINDOW(window), FALSE);
    gtk_window_set_default_size(GTK_WINDOW(window), 1280, 720);
    // The scrolled window only lets the page be taller than the window.
    GtkWidget *scroll = gtk_scrolled_window_new(), *page = gtk_fixed_new();
    gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(scroll), GTK_POLICY_EXTERNAL, GTK_POLICY_EXTERNAL);
    cells = g_new(GtkWidget *, count);
    for (int i = 0; i < count; i++) {
        char text[16], name[8];
        g_snprintf(text, sizeof text, "n %d", i);
        g_snprintf(name, sizeof name, "c%d", i % 16);
        cells[i] = gtk_label_new(text);
        gtk_label_set_xalign(GTK_LABEL(cells[i]), 0);
        gtk_widget_add_css_class(cells[i], name);
        gtk_widget_set_size_request(cells[i], 60, 24);
        gtk_fixed_put(GTK_FIXED(page), cells[i], i % 20 * 64, i / 20 * 28);
    }
    gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(scroll), page);
    gtk_window_set_child(GTK_WINDOW(window), scroll);
    gtk_window_present(GTK_WINDOW(window));
    g_signal_connect(gtk_widget_get_frame_clock(window), "after-paint", G_CALLBACK(after_paint), NULL);
    g_timeout_add(1000, idle_begin, app);
}

int main(int argc, char **argv) {
    count = argc > 1 ? atoi(argv[1]) : 100;
    GtkApplication *app = gtk_application_new(NULL, G_APPLICATION_NON_UNIQUE);
    g_signal_connect(app, "activate", G_CALLBACK(activate), NULL);
    return g_application_run(G_APPLICATION(app), 1, argv);
}
