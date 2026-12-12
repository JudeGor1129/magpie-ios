#ifndef MAGPIE_CORE_H
#define MAGPIE_CORE_H

#ifdef __cplusplus
extern "C" {
#endif

char *MagpieStart(char *rootPath);
void MagpieStop(void);
char *MagpieLastError(void);
char *MagpieImportURL(char *link);
char *MagpieImportPlugin(char *name, char *source);
void MagpieFree(char *value);

#ifdef __cplusplus
}
#endif

#endif
