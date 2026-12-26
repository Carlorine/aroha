// FFmpeg's headers for AMD's encoder name these, and the module of Libavutil contains every header. Nothing here is
// ever used on a Mac; it only lets `import Libavutil` compile.
#ifndef AROHA_AMF_FACTORY_H
#define AROHA_AMF_FACTORY_H

typedef struct AMFFactory AMFFactory;
typedef struct AMFContext AMFContext;
typedef struct AMFTrace AMFTrace;
typedef struct AMFDebug AMFDebug;
typedef enum AMF_MEMORY_TYPE { AMF_MEMORY_UNKNOWN = 0 } AMF_MEMORY_TYPE;
typedef enum AMF_SURFACE_FORMAT { AMF_SURFACE_UNKNOWN = 0 } AMF_SURFACE_FORMAT;

#endif
