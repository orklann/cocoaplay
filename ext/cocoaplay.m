#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <pthread.h>
#import <stdint.h>
#import <stdbool.h>
#import <string.h>

struct pcm_stream_player {
    AVAudioEngine *audio_engine;
    AVAudioSourceNode *source_node;
    AVAudioFormat *output_format;

    uint8_t *ring_buffer;
    size_t buffer_capacity;
    size_t read_index;
    size_t write_index;
    size_t available_bytes;
    uint32_t channels;

    pthread_mutex_t buffer_lock;
    bool is_running;
};

typedef struct pcm_stream_player pcm_stream_player_t;

struct pcm_stream_player {
    AVAudioEngine *audio_engine;
    AVAudioSourceNode *source_node;
    AVAudioFormat *output_format;

    uint8_t *ring_buffer;
    size_t buffer_capacity;
    size_t read_index;
    size_t write_index;
    size_t available_bytes;
    uint32_t channels;

    pthread_mutex_t buffer_lock;
    bool is_running;
};

#ifdef __cplusplus
extern "C" {
#endif

pcm_stream_player_t *play_pcm(double sample_rate, uint32_t channels);
size_t pcm_stream_write(pcm_stream_player_t *player, const void *pcm_bytes, size_t byte_count);
void pcm_stream_stop(pcm_stream_player_t *player);

#ifdef __cplusplus
}
#endif

static size_t ring_buffer_read_int16_to_float(pcm_stream_player_t *player,
                                            float *out_channels[],
                                            uint32_t frame_count) {
    pthread_mutex_lock(&player->buffer_lock);

    uint32_t channels = player->channels;
    size_t bytes_per_frame = channels * sizeof(int16_t);
    size_t frames_to_read = frame_count;
    size_t max_frames_available = player->available_bytes / bytes_per_frame;

    if (frames_to_read > max_frames_available) {
        frames_to_read = max_frames_available;
    }

    for (uint32_t frame = 0; frame < frames_to_read; frame++) {
        for (uint32_t ch = 0; ch < channels; ch++) {
            int16_t sample_i16 = 0;
            memcpy(&sample_i16, &player->ring_buffer[player->read_index], sizeof(int16_t));
            player->read_index = (player->read_index + sizeof(int16_t)) % player->buffer_capacity;
            player->available_bytes -= sizeof(int16_t);

            out_channels[ch][frame] = (float)sample_i16 / 32768.0f;
        }
    }

    pthread_mutex_unlock(&player->buffer_lock);

    // Zero-fill any underrun frames so the output stays clean.
    for (uint32_t ch = 0; ch < channels; ch++) {
        if (frames_to_read < frame_count) {
            memset(&out_channels[ch][frames_to_read],
                   0,
                   (frame_count - frames_to_read) * sizeof(float));
        }
    }

    return frames_to_read;
}

pcm_stream_player_t *play_pcm(double sample_rate, uint32_t channels) {
    if (sample_rate <= 0.0 || channels == 0) {
        return NULL;
    }

    pcm_stream_player_t *player = calloc(1, sizeof(pcm_stream_player_t));
    if (!player) {
        return NULL;
    }

    player->channels = channels;
    // ~1 second of int16 stereo at 48 kHz; adjust for latency vs. jitter tolerance.
    player->buffer_capacity = (size_t)(sample_rate * channels * sizeof(int16_t));
    player->ring_buffer = malloc(player->buffer_capacity);
    pthread_mutex_init(&player->buffer_lock, NULL);

    if (!player->ring_buffer) {
        pthread_mutex_destroy(&player->buffer_lock);
        free(player);
        return NULL;
    }

    player->output_format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:sample_rate
                                                                           channels:channels];
    player->audio_engine = [[AVAudioEngine alloc] init];

    __block pcm_stream_player_t *stream_ctx = player;
    player->source_node = [[AVAudioSourceNode alloc]
        initWithFormat:player->output_format
           renderBlock:^OSStatus(BOOL *is_silence,
                                 const AudioTimeStamp *timestamp,
                                 AVAudioFrameCount frame_count,
                                 AudioBufferList *output_data) {
               (void)timestamp;

               float *channel_ptrs[8] = {0};
               uint32_t active_channels = MIN(output_data->mNumberBuffers, 8u);
               for (uint32_t ch = 0; ch < active_channels; ch++) {
                   channel_ptrs[ch] = (float *)output_data->mBuffers[ch].mData;
               }

               size_t frames_read = ring_buffer_read_int16_to_float(stream_ctx,
                                                                    channel_ptrs,
                                                                    frame_count);
               *is_silence = (frames_read == 0);
               return noErr;
           }];

    [player->audio_engine attachNode:player->source_node];
    [player->audio_engine connect:player->source_node
                              to:player->audio_engine.mainMixerNode
                          format:player->output_format];

    NSError *engine_error = nil;
    if (![player->audio_engine startAndReturnError:&engine_error]) {
        NSLog(@"play_pcm failed to start AVAudioEngine: %@", engine_error);
        pcm_stream_stop(player);
        return NULL;
    }

    player->is_running = true;
    return player;
}

size_t pcm_stream_write(pcm_stream_player_t *player, const void *pcm_bytes, size_t byte_count) {
    if (!player || !player->is_running || !pcm_bytes || byte_count == 0) {
        return 0;
    }

    pthread_mutex_lock(&player->buffer_lock);

    size_t free_space = player->buffer_capacity - player->available_bytes;
    size_t bytes_to_write = MIN(byte_count, free_space);
    const uint8_t *src_bytes = (const uint8_t *)pcm_bytes;
    size_t written = 0;

    while (written < bytes_to_write) {
        size_t contiguous = MIN(bytes_to_write - written,
                                player->buffer_capacity - player->write_index);
        memcpy(&player->ring_buffer[player->write_index], src_bytes + written, contiguous);
        player->write_index = (player->write_index + contiguous) % player->buffer_capacity;
        player->available_bytes += contiguous;
        written += contiguous;
    }

    pthread_mutex_unlock(&player->buffer_lock);
    return written;
}

void pcm_stream_stop(pcm_stream_player_t *player) {
    if (!player) {
        return;
    }

    player->is_running = false;
    [player->audio_engine stop];

    if (player->source_node) {
        [player->audio_engine detachNode:player->source_node];
    }

    pthread_mutex_destroy(&player->buffer_lock);
    free(player->ring_buffer);
    player->ring_buffer = NULL;

    player->source_node = nil;
    player->output_format = nil;
    player->audio_engine = nil;

    free(player);
}
