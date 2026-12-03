#include <cstdio>

#include <unistd.h>

#include "my_application.h"

int main(int argc, char** argv) {
  g_autoptr(MyApplication) app = my_application_new();
  const int status = g_application_run(G_APPLICATION(app), argc, argv);
  // Flutter 3.50 disposes the GTK view and Mesa's GL driver while the raster
  // thread is still running, so both the old GTK close path and the process
  // exit handlers crash on X11 (flutter/flutter#196679, #189379). Dart has
  // already flushed storage before requesting exit, so skip the exit handlers.
  // This also skips the g_autoptr disposal of `app` (FqappWindow::dispose and
  // fqapp_linux_bridge_free); everything durable was released from Dart.
  // The flush guarantee only covers closes that go through
  // LinuxPlatform.onWindowClose. A future quit entry that only ends the run
  // loop (a D-Bus Quit action, a tray menu) reaches this line without it, so
  // route such entries through that close path instead.
  //
  // FQAPP_CLEAN_EXIT=1 restores the normal exit path: use it to check whether
  // a future exit crash comes from the engine teardown or from our own state,
  // and to compare against the upstream fix once flutter/flutter#189379 lands.
  if (g_getenv("FQAPP_CLEAN_EXIT") != nullptr) return status;
  // stderr/stdout may be a pipe or file; drop stdio buffers before _exit.
  std::fflush(nullptr);
  _exit(status);
}
