/* dr_mp3 0.7.3 core, extracted verbatim from miniaudio 0.11.25's
 * amalgamated miniaudio.h (dr_libs, public domain / MIT-0). The SPU bench
 * uses only drmp3dec_*; the streaming API is kept so the extraction stays
 * untouched and is discarded at link time by --gc-sections. */
#ifndef drmp3_h
#define drmp3_h
#ifdef __cplusplus
extern "C" {
#endif
#define MA_DR_MP3_STRINGIFY(x)      #x
#define MA_DR_MP3_XSTRINGIFY(x)     MA_DR_MP3_STRINGIFY(x)
#define MA_DR_MP3_VERSION_MAJOR     0
#define MA_DR_MP3_VERSION_MINOR     7
#define MA_DR_MP3_VERSION_REVISION  3
#define MA_DR_MP3_VERSION_STRING    MA_DR_MP3_XSTRINGIFY(MA_DR_MP3_VERSION_MAJOR) "." MA_DR_MP3_XSTRINGIFY(MA_DR_MP3_VERSION_MINOR) "." MA_DR_MP3_XSTRINGIFY(MA_DR_MP3_VERSION_REVISION)
#include <stddef.h>
#include <stdint.h>
#ifndef MA_API
#define MA_API
#endif
/* miniaudio's allocation-callback record, referenced by the streaming API
 * declarations only. The bench never allocates, so the layout is a stub. */
typedef struct
{
    void* (*onMalloc)(size_t, void*);
    void* (*onRealloc)(void*, size_t, void*);
    void (*onFree)(void*, void*);
    void* pUserData;
} ma_allocation_callbacks;
#define MA_DR_MP3_MAX_PCM_FRAMES_PER_MP3_FRAME  1152
#define MA_DR_MP3_MAX_SAMPLES_PER_FRAME         (MA_DR_MP3_MAX_PCM_FRAMES_PER_MP3_FRAME*2)
MA_API void drmp3_version(uint32_t* pMajor, uint32_t* pMinor, uint32_t* pRevision);
MA_API const char* drmp3_version_string(void);
#define MA_DR_MP3_MAX_BITRESERVOIR_BYTES      511
#define MA_DR_MP3_MAX_FREE_FORMAT_FRAME_SIZE  2304
#define MA_DR_MP3_MAX_L3_FRAME_PAYLOAD_BYTES  MA_DR_MP3_MAX_FREE_FORMAT_FRAME_SIZE
typedef struct
{
    int frame_bytes, channels, sample_rate, layer, bitrate_kbps;
} drmp3dec_frame_info;
typedef struct
{
    const uint8_t *buf;
    int pos, limit;
} drmp3_bs;
typedef struct
{
    const uint8_t *sfbtab;
    uint16_t part_23_length, big_values, scalefac_compress;
    uint8_t global_gain, block_type, mixed_block_flag, n_long_sfb, n_short_sfb;
    uint8_t table_select[3], region_count[3], subblock_gain[3];
    uint8_t preflag, scalefac_scale, count1_table, scfsi;
} drmp3_L3_gr_info;
typedef struct
{
    drmp3_bs bs;
    uint8_t maindata[MA_DR_MP3_MAX_BITRESERVOIR_BYTES + MA_DR_MP3_MAX_L3_FRAME_PAYLOAD_BYTES];
    drmp3_L3_gr_info gr_info[4];
    float grbuf[2][576], scf[40], syn[18 + 15][2*32];
    uint8_t ist_pos[2][39];
} drmp3dec_scratch;
typedef struct
{
    float mdct_overlap[2][9*32], qmf_state[15*2*32];
    int reserv, free_format_bytes;
    uint8_t header[4], reserv_buf[511];
    drmp3dec_scratch scratch;
} drmp3dec;
MA_API void drmp3dec_init(drmp3dec *dec);
MA_API int drmp3dec_decode_frame(drmp3dec *dec, const uint8_t *mp3, int mp3_bytes, void *pcm, drmp3dec_frame_info *info);
MA_API void drmp3dec_f32_to_s16(const float *in, int16_t *out, size_t num_samples);
typedef enum
{
    MA_DR_MP3_SEEK_SET,
    MA_DR_MP3_SEEK_CUR,
    MA_DR_MP3_SEEK_END
} drmp3_seek_origin;
typedef struct
{
    uint64_t seekPosInBytes;
    uint64_t pcmFrameIndex;
    uint16_t mp3FramesToDiscard;
    uint16_t pcmFramesToDiscard;
} drmp3_seek_point;
typedef enum
{
    MA_DR_MP3_METADATA_TYPE_ID3V1,
    MA_DR_MP3_METADATA_TYPE_ID3V2,
    MA_DR_MP3_METADATA_TYPE_APE,
    MA_DR_MP3_METADATA_TYPE_XING,
    MA_DR_MP3_METADATA_TYPE_VBRI
} drmp3_metadata_type;
typedef struct
{
    drmp3_metadata_type type;
    const void* pRawData;
    size_t rawDataSize;
} drmp3_metadata;
typedef size_t (* drmp3_read_proc)(void* pUserData, void* pBufferOut, size_t bytesToRead);
typedef int (* drmp3_seek_proc)(void* pUserData, int offset, drmp3_seek_origin origin);
typedef int (* drmp3_tell_proc)(void* pUserData, int64_t* pCursor);
typedef void (* drmp3_meta_proc)(void* pUserData, const drmp3_metadata* pMetadata);
typedef struct
{
    uint32_t channels;
    uint32_t sampleRate;
} drmp3_config;
typedef struct
{
    drmp3dec decoder;
    uint32_t channels;
    uint32_t sampleRate;
    drmp3_read_proc onRead;
    drmp3_seek_proc onSeek;
    drmp3_meta_proc onMeta;
    void* pUserData;
    void* pUserDataMeta;
    ma_allocation_callbacks allocationCallbacks;
    uint32_t mp3FrameChannels;
    uint32_t mp3FrameSampleRate;
    uint32_t pcmFramesConsumedInMP3Frame;
    uint32_t pcmFramesRemainingInMP3Frame;
    uint8_t pcmFrames[sizeof(float)*MA_DR_MP3_MAX_SAMPLES_PER_FRAME];
    uint64_t currentPCMFrame;
    uint64_t streamCursor;
    uint64_t streamLength;
    uint64_t streamStartOffset;
    drmp3_seek_point* pSeekPoints;
    uint32_t seekPointCount;
    uint32_t delayInPCMFrames;
    uint32_t paddingInPCMFrames;
    uint64_t totalPCMFrameCount;
    int isVBR;
    int isCBR;
    size_t dataSize;
    size_t dataCapacity;
    size_t dataConsumed;
    uint8_t* pData;
    int atEnd;
    struct
    {
        const uint8_t* pData;
        size_t dataSize;
        size_t currentReadPos;
    } memory;
} drmp3;
MA_API int drmp3_init(drmp3* pMP3, drmp3_read_proc onRead, drmp3_seek_proc onSeek, drmp3_tell_proc onTell, drmp3_meta_proc onMeta, void* pUserData, const ma_allocation_callbacks* pAllocationCallbacks);
MA_API int drmp3_init_memory_with_metadata(drmp3* pMP3, const void* pData, size_t dataSize, drmp3_meta_proc onMeta, void* pUserDataMeta, const ma_allocation_callbacks* pAllocationCallbacks);
MA_API int drmp3_init_memory(drmp3* pMP3, const void* pData, size_t dataSize, const ma_allocation_callbacks* pAllocationCallbacks);
#ifndef MA_DR_MP3_NO_STDIO
MA_API int drmp3_init_file_with_metadata(drmp3* pMP3, const char* pFilePath, drmp3_meta_proc onMeta, void* pUserDataMeta, const ma_allocation_callbacks* pAllocationCallbacks);
MA_API int drmp3_init_file_with_metadata_w(drmp3* pMP3, const wchar_t* pFilePath, drmp3_meta_proc onMeta, void* pUserDataMeta, const ma_allocation_callbacks* pAllocationCallbacks);
MA_API int drmp3_init_file(drmp3* pMP3, const char* pFilePath, const ma_allocation_callbacks* pAllocationCallbacks);
MA_API int drmp3_init_file_w(drmp3* pMP3, const wchar_t* pFilePath, const ma_allocation_callbacks* pAllocationCallbacks);
#endif
MA_API void drmp3_uninit(drmp3* pMP3);
MA_API uint64_t drmp3_read_pcm_frames_f32(drmp3* pMP3, uint64_t framesToRead, float* pBufferOut);
MA_API uint64_t drmp3_read_pcm_frames_s16(drmp3* pMP3, uint64_t framesToRead, int16_t* pBufferOut);
MA_API int drmp3_seek_to_pcm_frame(drmp3* pMP3, uint64_t frameIndex);
MA_API uint64_t drmp3_get_pcm_frame_count(drmp3* pMP3);
MA_API uint64_t drmp3_get_mp3_frame_count(drmp3* pMP3);
MA_API int drmp3_get_mp3_and_pcm_frame_count(drmp3* pMP3, uint64_t* pMP3FrameCount, uint64_t* pPCMFrameCount);
MA_API int drmp3_calculate_seek_points(drmp3* pMP3, uint32_t* pSeekPointCount, drmp3_seek_point* pSeekPoints);
MA_API int drmp3_bind_seek_table(drmp3* pMP3, uint32_t seekPointCount, drmp3_seek_point* pSeekPoints);
MA_API float* drmp3_open_and_read_pcm_frames_f32(drmp3_read_proc onRead, drmp3_seek_proc onSeek, drmp3_tell_proc onTell, void* pUserData, drmp3_config* pConfig, uint64_t* pTotalFrameCount, const ma_allocation_callbacks* pAllocationCallbacks);
MA_API int16_t* drmp3_open_and_read_pcm_frames_s16(drmp3_read_proc onRead, drmp3_seek_proc onSeek, drmp3_tell_proc onTell, void* pUserData, drmp3_config* pConfig, uint64_t* pTotalFrameCount, const ma_allocation_callbacks* pAllocationCallbacks);
MA_API float* drmp3_open_memory_and_read_pcm_frames_f32(const void* pData, size_t dataSize, drmp3_config* pConfig, uint64_t* pTotalFrameCount, const ma_allocation_callbacks* pAllocationCallbacks);
MA_API int16_t* drmp3_open_memory_and_read_pcm_frames_s16(const void* pData, size_t dataSize, drmp3_config* pConfig, uint64_t* pTotalFrameCount, const ma_allocation_callbacks* pAllocationCallbacks);
#ifndef MA_DR_MP3_NO_STDIO
MA_API float* drmp3_open_file_and_read_pcm_frames_f32(const char* filePath, drmp3_config* pConfig, uint64_t* pTotalFrameCount, const ma_allocation_callbacks* pAllocationCallbacks);
MA_API int16_t* drmp3_open_file_and_read_pcm_frames_s16(const char* filePath, drmp3_config* pConfig, uint64_t* pTotalFrameCount, const ma_allocation_callbacks* pAllocationCallbacks);
#endif
MA_API void* drmp3_malloc(size_t sz, const ma_allocation_callbacks* pAllocationCallbacks);
MA_API void drmp3_free(void* p, const ma_allocation_callbacks* pAllocationCallbacks);
#ifdef __cplusplus
}
#endif
#endif
/* dr_mp3_h end */