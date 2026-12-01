#include <gio/gio.h>
#include <gio/gunixfdlist.h>

#include <fcntl.h>
#include <unistd.h>

#include <cstdio>

namespace {
constexpr const char* kService = "org.kde.KWin.ScreenShot2";
constexpr const char* kObjectPath = "/org/kde/KWin/ScreenShot2";
constexpr const char* kInterface = "org.kde.KWin.ScreenShot2";
constexpr int kTimeoutMs = 2500;
}  // namespace

int main(int argc, char** argv) {
  if (argc != 2 || argv[1] == nullptr) {
    std::fprintf(stderr, "Usage: black_hydra_kwin_capture <raw-output-file>\n");
    return 2;
  }

  const int output_fd = open(argv[1], O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
  if (output_fd < 0) {
    std::perror("open screenshot output");
    return 3;
  }

  GError* error = nullptr;
  GDBusConnection* connection = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &error);
  if (connection == nullptr) {
    std::fprintf(stderr, "Session D-Bus unavailable: %s\n",
                 error != nullptr ? error->message : "unknown GIO error");
    g_clear_error(&error);
    close(output_fd);
    return 4;
  }

  GUnixFDList* fd_list = g_unix_fd_list_new();
  const gint fd_handle = g_unix_fd_list_append(fd_list, output_fd, &error);
  close(output_fd);
  if (fd_handle < 0) {
    std::fprintf(stderr, "Cannot export screenshot FD: %s\n",
                 error != nullptr ? error->message : "unknown GIO error");
    g_clear_error(&error);
    g_object_unref(fd_list);
    g_object_unref(connection);
    return 5;
  }

  GVariantBuilder options;
  g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&options, "{sv}", "include-cursor", g_variant_new_boolean(TRUE));
  GVariant* parameters = g_variant_new("(a{sv}h)", &options, fd_handle);
  GUnixFDList* returned_fds = nullptr;
  GVariant* reply = g_dbus_connection_call_with_unix_fd_list_sync(
      connection, kService, kObjectPath, kInterface, "CaptureActiveScreen",
      parameters, G_VARIANT_TYPE("(a{sv})"), G_DBUS_CALL_FLAGS_NONE,
      kTimeoutMs, fd_list, &returned_fds, nullptr, &error);

  g_clear_object(&returned_fds);
  g_object_unref(fd_list);
  g_object_unref(connection);

  if (reply == nullptr) {
    std::fprintf(stderr, "KWin ScreenShot2 failed: %s\n", error != nullptr ? error->message : "unknown D-Bus error");
    g_clear_error(&error);
    return 6;
  }

  GVariant* metadata = nullptr;
  g_variant_get(reply, "(@a{sv})", &metadata);
  gchar* printed = g_variant_print(metadata, TRUE);
  std::puts(printed);

  g_free(printed);
  g_variant_unref(metadata);
  g_variant_unref(reply);
  return 0;
}
