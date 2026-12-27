#include <mach-o/dyld.h>
#include <unistd.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <libgen.h>
#include <stdlib.h>
int main(int argc,char **argv) {
    char exe[PATH_MAX],resolved[PATH_MAX],core[PATH_MAX];
    uint32_t n=sizeof exe;
    if (_NSGetExecutablePath(exe,&n) || !realpath(exe,resolved)) return 1;
    int len=snprintf(core,sizeof core,"%s/../Helpers/NativeKM",dirname(resolved));
    if(len<0 || len>=PATH_MAX) return 1;
    execl(core,core,argc==2 && !strcmp(argv[1],"--offline") ? "--offline" : "--resident",(char *)NULL);
    return 1;
}
