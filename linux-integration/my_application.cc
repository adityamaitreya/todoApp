#include "my_application.h"
#include <flutter_linux/flutter_linux.h>
#include "flutter/generated_plugin_registrant.h"
#include <cstring>

struct _MyApplication {
  GtkApplication parent_instance;
  GtkWindow* window;
  gboolean resident;
};
G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static gboolean on_close(GtkWidget* window, GdkEvent*, gpointer data) {
  auto* self = MY_APPLICATION(data);
  if (!self->resident) return FALSE;
  gtk_widget_hide(window);
  return TRUE;
}

static void ensure_window(MyApplication* self) {
  if (self->window) return;
  GtkWidget* window = gtk_application_window_new(GTK_APPLICATION(self));
  self->window = GTK_WINDOW(window);
  gtk_window_set_icon_name(self->window, "dev.aditya.todo_app");
  gtk_window_set_title(self->window, "Today");
  gtk_window_set_default_size(self->window, 800, 740);
  g_signal_connect(window, "delete-event", G_CALLBACK(on_close), self);
  g_signal_connect(window, "destroy", G_CALLBACK(gtk_widget_destroyed), &self->window);
  g_autoptr(FlDartProject) project = fl_dart_project_new();
  FlView* view = fl_view_new(project);
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));
  gtk_widget_show(GTK_WIDGET(view));
  gtk_widget_realize(GTK_WIDGET(view));
  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Register app_links before GTK delivers the first command-line URI, including
// a browser callback that cold-starts the process.
static void startup(GApplication* app) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(app);
  ensure_window(MY_APPLICATION(app));
}

static void activate(GApplication* app) {
  auto* self = MY_APPLICATION(app);
  ensure_window(self);
  gtk_window_present(self->window);
}

static gint command_line(GApplication* app, GApplicationCommandLine* cmd) {
  int argc = 0;
  g_auto(GStrv) argv = g_application_command_line_get_arguments(cmd, &argc);
  auto* self = MY_APPLICATION(app);
  if (argc > 1 && std::strcmp(argv[1], "--desklet") == 0) {
    self->resident = TRUE;
    ensure_window(self);
    return 0;
  }
  // flutter run supplies Dart arguments to the runner. The task list has no
  // positional input, so every ordinary launch opens the same window.
  g_application_activate(app);
  return 0;
}

static void my_application_init(MyApplication*) {}
static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->startup = startup;
  G_APPLICATION_CLASS(klass)->activate = activate;
  G_APPLICATION_CLASS(klass)->command_line = command_line;
}
MyApplication* my_application_new() {
  return MY_APPLICATION(g_object_new(my_application_get_type(),
    "application-id", APPLICATION_ID, "flags", G_APPLICATION_HANDLES_COMMAND_LINE, nullptr));
}
