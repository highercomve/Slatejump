#include <gio/gio.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <wayland-client.h>
#include <xcb/xcb.h>
#include "wlr-foreign-toplevel-management.h"

enum { MAX_WINDOWS = 512, MAX_TEXT = 1024 };
enum backend { WAYLAND, GNOME, X11 };

struct window {
    uint32_t id;
    char *title;
    char *app;
    struct zwlr_foreign_toplevel_handle_v1 *handle;
};

struct session {
    enum backend backend;
    GPtrArray *windows;
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_seat *seat;
    struct zwlr_foreign_toplevel_manager_v1 *manager;
    GDBusConnection *bus;
    xcb_connection_t *xcb;
    xcb_window_t root;
};

static const char bus_name[] = "io.github.highercomve.Slatejump.Windows";
static const char bus_path[] = "/io/github/highercomve/Slatejump/Windows";

static void set_text(char **field, const char *value) {
    g_free(*field);
    *field = g_strndup(value ? value : "", MAX_TEXT);
}

static void free_window(gpointer value) {
    struct window *window = value;
    if (window->handle)
        zwlr_foreign_toplevel_handle_v1_destroy(window->handle);
    g_free(window->title);
    g_free(window->app);
    g_free(window);
}

void slatejump_windows_close(struct session *session) {
    g_ptr_array_unref(session->windows);
    if (session->manager)
        zwlr_foreign_toplevel_manager_v1_destroy(session->manager);
    if (session->seat)
        wl_seat_destroy(session->seat);
    if (session->registry)
        wl_registry_destroy(session->registry);
    if (session->display)
        wl_display_disconnect(session->display);
    if (session->bus)
        g_object_unref(session->bus);
    if (session->xcb)
        xcb_disconnect(session->xcb);
    g_free(session);
}

static struct window *add_window(struct session *session, uint32_t id) {
    if (session->windows->len >= MAX_WINDOWS)
        return NULL;
    struct window *window = g_new0(struct window, 1);
    window->id = id;
    g_ptr_array_add(session->windows, window);
    return window;
}

static void wl_title(void *data, struct zwlr_foreign_toplevel_handle_v1 *handle, const char *title) {
    (void)handle;
    set_text(&((struct window *)data)->title, title);
}

static void wl_app(void *data, struct zwlr_foreign_toplevel_handle_v1 *handle, const char *app) {
    (void)handle;
    set_text(&((struct window *)data)->app, app);
}

static void wl_output(void *data, struct zwlr_foreign_toplevel_handle_v1 *handle, struct wl_output *output) {
    (void)data; (void)handle; (void)output;
}

static void wl_state(void *data, struct zwlr_foreign_toplevel_handle_v1 *handle, struct wl_array *state) {
    (void)data; (void)handle; (void)state;
}

static void wl_done(void *data, struct zwlr_foreign_toplevel_handle_v1 *handle) {
    (void)data; (void)handle;
}

static void wl_closed(void *data, struct zwlr_foreign_toplevel_handle_v1 *handle) {
    zwlr_foreign_toplevel_handle_v1_destroy(handle);
    ((struct window *)data)->handle = NULL;
}

static const struct zwlr_foreign_toplevel_handle_v1_listener handle_listener = {
    .title = wl_title, .app_id = wl_app, .output_enter = wl_output, .output_leave = wl_output,
    .state = wl_state, .done = wl_done, .closed = wl_closed,
};

static void wl_toplevel(void *data, struct zwlr_foreign_toplevel_manager_v1 *manager,
                        struct zwlr_foreign_toplevel_handle_v1 *handle) {
    (void)manager;
    struct session *session = data;
    struct window *window = add_window(session, session->windows->len);
    if (!window) {
        zwlr_foreign_toplevel_handle_v1_destroy(handle);
        return;
    }
    window->handle = handle;
    zwlr_foreign_toplevel_handle_v1_add_listener(handle, &handle_listener, window);
}

static void wl_finished(void *data, struct zwlr_foreign_toplevel_manager_v1 *manager) {
    zwlr_foreign_toplevel_manager_v1_destroy(manager);
    ((struct session *)data)->manager = NULL;
}

static const struct zwlr_foreign_toplevel_manager_v1_listener manager_listener = {
    .toplevel = wl_toplevel, .finished = wl_finished,
};

static void wl_global(void *data, struct wl_registry *registry, uint32_t name,
                      const char *interface, uint32_t version) {
    (void)version;
    struct session *session = data;
    if (!session->manager && strcmp(interface, zwlr_foreign_toplevel_manager_v1_interface.name) == 0) {
        session->manager = wl_registry_bind(registry, name, &zwlr_foreign_toplevel_manager_v1_interface, 1);
        if (session->manager)
            zwlr_foreign_toplevel_manager_v1_add_listener(session->manager, &manager_listener, session);
    } else if (!session->seat && strcmp(interface, wl_seat_interface.name) == 0) {
        session->seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
    }
}

static void wl_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data; (void)registry; (void)name;
}

static const struct wl_registry_listener registry_listener = {
    .global = wl_global, .global_remove = wl_global_remove,
};

static bool load_wayland(struct session *session) {
    session->display = wl_display_connect(NULL);
    if (!session->display)
        return false;
    session->registry = wl_display_get_registry(session->display);
    if (!session->registry)
        return false;
    wl_registry_add_listener(session->registry, &registry_listener, session);
    if (wl_display_roundtrip(session->display) < 0 || !session->manager || !session->seat)
        return false;
    return wl_display_roundtrip(session->display) >= 0 && session->manager != NULL;
}

static GVariant *gnome_call(struct session *session, const char *method, GVariant *args,
                            const GVariantType *type) {
    return g_dbus_connection_call_sync(session->bus, bus_name, bus_path, bus_name, method,
                                        args, type, G_DBUS_CALL_FLAGS_NO_AUTO_START, 700, NULL, NULL);
}

static bool load_gnome(struct session *session) {
    session->bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!session->bus)
        return false;
    GVariant *result = gnome_call(session, "List", NULL, G_VARIANT_TYPE("(a(uss))"));
    if (!result)
        return false;
    GVariantIter *rows = NULL;
    g_variant_get(result, "(a(uss))", &rows);
    const char *title, *app;
    uint32_t id;
    for (size_t i = 0; i < MAX_WINDOWS && g_variant_iter_next(rows, "(u&s&s)", &id, &title, &app); i++) {
        struct window *window = add_window(session, id);
        set_text(&window->title, title);
        set_text(&window->app, app);
    }
    g_variant_iter_free(rows);
    g_variant_unref(result);
    return true;
}

static xcb_atom_t atom(xcb_connection_t *xcb, const char *name) {
    xcb_intern_atom_cookie_t cookie = xcb_intern_atom(xcb, 1, strlen(name), name);
    xcb_intern_atom_reply_t *reply = xcb_intern_atom_reply(xcb, cookie, NULL);
    xcb_atom_t value = reply ? reply->atom : XCB_ATOM_NONE;
    free(reply);
    return value;
}

static xcb_get_property_reply_t *property(xcb_connection_t *xcb, xcb_window_t window,
                                           xcb_atom_t key, uint32_t length) {
    if (!key)
        return NULL;
    return xcb_get_property_reply(xcb, xcb_get_property(xcb, 0, window, key,
                                                        XCB_GET_PROPERTY_TYPE_ANY, 0, length), NULL);
}

static char *text_property(xcb_connection_t *xcb, xcb_window_t id, xcb_atom_t key, bool wm_class) {
    xcb_get_property_reply_t *reply = property(xcb, id, key, MAX_TEXT / 4);
    if (!reply || reply->format != 8) {
        free(reply);
        return NULL;
    }
    const char *text = xcb_get_property_value(reply);
    size_t length = xcb_get_property_value_length(reply);
    if (wm_class) {
        const char *separator = memchr(text, '\0', length);
        if (separator && separator + 1 < text + length) {
            length -= (size_t)(separator + 1 - text);
            text = separator + 1;
        }
    }
    char *copy = g_strndup(text, length);
    free(reply);
    return copy;
}

static bool load_x11(struct session *session) {
    int screen_index;
    session->xcb = xcb_connect(NULL, &screen_index);
    xcb_connection_t *xcb = session->xcb;
    if (xcb_connection_has_error(xcb))
        return false;
    xcb_screen_iterator_t screens = xcb_setup_roots_iterator(xcb_get_setup(xcb));
    for (int i = 0; i < screen_index && screens.rem; i++)
        xcb_screen_next(&screens);
    if (!screens.rem)
        return false;
    session->root = screens.data->root;
    xcb_get_property_reply_t *list = property(xcb, session->root, atom(xcb, "_NET_CLIENT_LIST"), MAX_WINDOWS);
    if (!list || list->format != 32 || list->type != XCB_ATOM_WINDOW) {
        free(list);
        return false;
    }
    xcb_atom_t title_key = atom(xcb, "_NET_WM_NAME");
    xcb_atom_t state_key = atom(xcb, "_NET_WM_STATE");
    xcb_atom_t skip = atom(xcb, "_NET_WM_STATE_SKIP_TASKBAR");
    xcb_window_t *ids = xcb_get_property_value(list);
    size_t count = xcb_get_property_value_length(list) / sizeof(*ids);
    for (size_t i = 0; i < count; i++) {
        xcb_get_property_reply_t *states = property(xcb, ids[i], state_key, 32);
        bool hidden = false;
        if (states && states->format == 32 && skip) {
            const xcb_atom_t *values = xcb_get_property_value(states);
            for (size_t j = 0; j < xcb_get_property_value_length(states) / sizeof(*values); j++)
                hidden |= values[j] == skip;
        }
        free(states);
        if (hidden)
            continue;
        struct window *window = add_window(session, ids[i]);
        if (!window)
            break;
        window->title = text_property(xcb, ids[i], title_key, false);
        if (!window->title)
            window->title = text_property(xcb, ids[i], XCB_ATOM_WM_NAME, false);
        window->app = text_property(xcb, ids[i], XCB_ATOM_WM_CLASS, true);
    }
    free(list);
    return true;
}

static struct session *open_backend(enum backend backend, bool (*load)(struct session *)) {
    struct session *session = g_new0(struct session, 1);
    session->windows = g_ptr_array_new_with_free_func(free_window);
    session->backend = backend;
    if (load(session))
        return session;
    slatejump_windows_close(session);
    return NULL;
}

struct session *slatejump_windows_open(void) {
    if (g_getenv("WAYLAND_DISPLAY")) {
        struct session *session = open_backend(WAYLAND, load_wayland);
        return session ? session : open_backend(GNOME, load_gnome);
    }
    return g_getenv("DISPLAY") ? open_backend(X11, load_x11) : NULL;
}

typedef bool (*visit_fn)(void *, uint32_t, const char *, const char *);

void slatejump_windows_visit(struct session *session, visit_fn visit, void *data) {
    for (size_t i = 0; i < session->windows->len; i++) {
        struct window *window = g_ptr_array_index(session->windows, i);
        if (session->backend == WAYLAND && !window->handle)
            continue;
        if (!visit(data, window->id, window->title ? window->title : "", window->app ? window->app : ""))
            break;
    }
}

static bool focus_x11(struct session *session, uint32_t id) {
    xcb_atom_t active = atom(session->xcb, "_NET_ACTIVE_WINDOW");
    if (!active)
        return false;
    xcb_client_message_event_t event = {
        .response_type = XCB_CLIENT_MESSAGE, .format = 32, .window = id, .type = active,
        .data.data32 = {2, XCB_CURRENT_TIME, XCB_WINDOW_NONE, 0, 0},
    };
    xcb_void_cookie_t cookie = xcb_send_event_checked(session->xcb, 0, session->root,
        XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY,
        (const char *)&event);
    xcb_generic_error_t *error = xcb_request_check(session->xcb, cookie);
    bool success = error == NULL && xcb_connection_has_error(session->xcb) == 0;
    free(error);
    return success;
}

bool slatejump_windows_focus(struct session *session, uint32_t id) {
    switch (session->backend) {
    case WAYLAND:
        if (wl_display_roundtrip(session->display) < 0 || id >= session->windows->len)
            return false;
        struct window *window = g_ptr_array_index(session->windows, id);
        if (!window->handle || !session->seat)
            return false;
        zwlr_foreign_toplevel_handle_v1_activate(window->handle, session->seat);
        return wl_display_roundtrip(session->display) >= 0;
    case GNOME: {
        GVariant *result = gnome_call(session, "Focus", g_variant_new("(u)", id), G_VARIANT_TYPE("(b)"));
        if (!result)
            return false;
        gboolean focused;
        g_variant_get(result, "(b)", &focused);
        g_variant_unref(result);
        return focused;
    }
    case X11:
        return focus_x11(session, id);
    }
    return false;
}
