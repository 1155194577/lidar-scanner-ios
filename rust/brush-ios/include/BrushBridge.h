#ifndef BRUSH_BRIDGE_H
#define BRUSH_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef uint32_t BrushExitCode;
enum {
    BrushExitCodeSuccess = 0,
    BrushExitCodeCancelled = 1,
    BrushExitCodeError = 2,
};

typedef uint32_t BrushProgressKind;
enum {
    BrushProgressStarting = 0,
    BrushProgressTrainingStep = 1,
    BrushProgressExporting = 2,
    BrushProgressDone = 3,
    BrushProgressPaused = 4,
};

typedef struct BrushProgressEvent {
    BrushProgressKind kind;
    uint32_t iter;
    uint32_t total_iters;
    uint32_t splat_count;
} BrushProgressEvent;

typedef struct BrushTrainOptions {
    uint32_t total_train_steps;
    uint32_t refine_every;
    uint32_t max_splats;
    uint32_t max_resolution;
    uint32_t max_frames; /* Zero leaves the frame count unset. */
    uint64_t max_scene_batch_cache_bytes;
    uint32_t sh_degree;
    uint32_t export_every;
    const char *output_path;
    const char *export_name;
} BrushTrainOptions;

typedef struct BrushTrainControl BrushTrainControl;
typedef void (*BrushProgressCallback)(BrushProgressEvent event, void *user_data);

BrushTrainControl *brush_train_control_new(void);
void brush_train_control_cancel(const BrushTrainControl *control);
void brush_train_control_set_paused(const BrushTrainControl *control, bool paused);
void brush_train_control_set_throttle_ms(const BrushTrainControl *control, uint32_t throttle_ms);
/* Keep the control alive until training and all concurrent control calls have returned. */
void brush_train_control_free(BrushTrainControl *control);

/* Synchronous. Strings are UTF-8 and required. A relative output path is
 * resolved against the dataset's parent. Use a .ply basename for export_name;
 * {iter} is optional. The optional callback runs on the caller's thread.
 * Pass NULL for control to run without external pause or cancellation. */
BrushExitCode brush_train_and_save(const char *dataset_path,
                                   const BrushTrainOptions *options,
                                   const BrushTrainControl *control,
                                   BrushProgressCallback progress_callback,
                                   void *user_data);

#ifdef __cplusplus
}
#endif

#endif
