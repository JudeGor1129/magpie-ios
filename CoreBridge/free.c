#include <stdlib.h>
#include <stdatomic.h>

typedef void (*MagpieWorkCallback)(void);
static _Atomic(MagpieWorkCallback) magpieObserver;

void MagpieObserveGatewayWork(MagpieWorkCallback observer) {
  atomic_store(&magpieObserver, observer);
}

void MagpieNotifyGatewayWork(void) {
  MagpieWorkCallback observer = atomic_load(&magpieObserver);
  if (observer) observer();
}

void MagpieFree(char *value) {
  free(value);
}
