// Umbrella header for the GTK4 stack used by PeaUI (GTK, Cairo, Pango, GdkPixbuf, GIO).
#include <gtk/gtk.h>
#include <pango/pangocairo.h>
#include <gdk-pixbuf/gdk-pixbuf.h>
#include <gio/gio.h>

static inline GtkWidget *pea_popover_new(GtkWidget *parent, GtkWidget *child) {
    GtkWidget *p = gtk_popover_new();
    gtk_popover_set_has_arrow(GTK_POPOVER(p), 0);
    gtk_popover_set_autohide(GTK_POPOVER(p), 1);
    gtk_widget_add_css_class(p, "pea-menu");
    gtk_popover_set_child(GTK_POPOVER(p), child);
    gtk_widget_set_parent(p, parent);
    return p;
}

static inline void pea_popover_popup_at(GtkWidget *p, int x, int y) {
    GdkRectangle rect = { x, y, 1, 1 };
    gtk_popover_set_pointing_to(GTK_POPOVER(p), &rect);
    gtk_popover_popup(GTK_POPOVER(p));
}

static inline void pea_popover_popdown(GtkWidget *p) {
    gtk_popover_popdown(GTK_POPOVER(p));
}

static inline GtkWidget *pea_menu_box(void) {
    return gtk_box_new(GTK_ORIENTATION_VERTICAL, 2);
}

static inline void pea_box_append(GtkWidget *box, GtkWidget *child) {
    gtk_box_append(GTK_BOX(box), child);
}

static inline GtkWidget *pea_menu_button(const char *label) {
    GtkWidget *b = gtk_button_new_with_label(label);
    gtk_button_set_has_frame(GTK_BUTTON(b), 0);
    GtkWidget *child = gtk_button_get_child(GTK_BUTTON(b));
    if (child) gtk_widget_set_halign(child, GTK_ALIGN_START);
    return b;
}

static inline GtkWidget *pea_menu_label(const char *text) {
    GtkWidget *l = gtk_label_new(text);
    gtk_widget_set_halign(l, GTK_ALIGN_START);
    gtk_widget_add_css_class(l, "pea-ver");
    return l;
}

static inline GtkWidget *pea_menu_separator(void) {
    return gtk_separator_new(GTK_ORIENTATION_HORIZONTAL);
}
