#ifndef MAGPIE_CORE_H
#define MAGPIE_CORE_H

#ifdef __cplusplus
extern "C" {
#endif

char *MagpieStart(char *rootPath);
void MagpieStop(void);
char *MagpieLastError(void);
char *MagpieImportURL(char *link);
char *MagpieSetLocalGateway(char *host, char *port, int enabled, int rotate);
char *MagpieLocalGatewayInfo(int reveal);
void MagpieObserveGatewayWork(void (*observer)(void));
int MagpieGatewayPending(void);
int MagpieGatewayBeginBatch(void);
int MagpieGatewayBatchPending(void);
void MagpieGatewayEndBatch(void);
char *MagpieWebShareInfo(int reveal);
char *MagpieSetWebShare(const char *host, const char *port, int enabled, int rotate);
int MagpieWebShareBusy(void);
int MagpieSystemLogin(char *address, int enabled);
char *MagpieImportPlugin(char *name, char *source);
char *MagpieImportPluginBundle(const void *archiveBytes, int archiveLength, int isSource);
char *MagpieWebsiteAccounts(const char *frame, int list);
void MagpieFree(char *value);

#ifdef __cplusplus
}
#endif

#endif
