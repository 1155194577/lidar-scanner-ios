use std::{
    ffi::{CStr, c_char, c_void},
    fs,
    panic::{AssertUnwindSafe, catch_unwind},
    path::{Component, Path, PathBuf},
    sync::atomic::{AtomicBool, AtomicU32, Ordering::Relaxed},
    time::{Duration, Instant},
};

use brush_process::{
    DataSource, ProcessDevice, burn_init_setup,
    config::TrainStreamConfig,
    create_process_with_device,
    message::{ProcessMessage, TrainMessage},
};
use tokio::sync::OnceCell;
use tokio_stream::StreamExt;

static DEVICE: OnceCell<ProcessDevice> = OnceCell::const_new();
const CONTROL_INTERVAL: Duration = Duration::from_millis(100);

#[repr(u32)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BrushExitCode {
    Success = 0,
    Cancelled = 1,
    Error = 2,
}

#[repr(u32)]
#[derive(Clone, Copy)]
pub enum BrushProgressKind {
    Starting = 0,
    TrainingStep = 1,
    Exporting = 2,
    Done = 3,
    Paused = 4,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct BrushProgressEvent {
    pub kind: BrushProgressKind,
    pub iter: u32,
    pub total_iters: u32,
    pub splat_count: u32,
}

#[repr(C)]
pub struct BrushTrainOptions {
    pub total_train_steps: u32,
    pub refine_every: u32,
    pub max_splats: u32,
    pub max_resolution: u32,
    pub max_frames: u32,
    pub max_scene_batch_cache_bytes: u64,
    pub sh_degree: u32,
    pub export_every: u32,
    pub output_path: *const c_char,
    pub export_name: *const c_char,
}

#[derive(Default)]
pub struct BrushTrainControl {
    cancelled: AtomicBool,
    paused: AtomicBool,
    throttle_ms: AtomicU32,
}

#[unsafe(no_mangle)]
pub extern "C" fn brush_train_control_new() -> *mut BrushTrainControl {
    Box::into_raw(Box::default())
}

/// # Safety
/// A non-null control must be live for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brush_train_control_cancel(control: *const BrushTrainControl) {
    if let Some(control) = unsafe { control.as_ref() } {
        control.cancelled.store(true, Relaxed);
    }
}

/// # Safety
/// A non-null control must be live for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brush_train_control_set_paused(
    control: *const BrushTrainControl,
    paused: bool,
) {
    if let Some(control) = unsafe { control.as_ref() } {
        control.paused.store(paused, Relaxed);
    }
}

/// # Safety
/// A non-null control must be live for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brush_train_control_set_throttle_ms(
    control: *const BrushTrainControl,
    throttle_ms: u32,
) {
    if let Some(control) = unsafe { control.as_ref() } {
        control.throttle_ms.store(throttle_ms, Relaxed);
    }
}

/// # Safety
/// A non-null control must come from `brush_train_control_new` and no calls may still use it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brush_train_control_free(control: *mut BrushTrainControl) {
    if !control.is_null() {
        drop(unsafe { Box::from_raw(control) });
    }
}

pub type BrushProgressCallback = extern "C" fn(BrushProgressEvent, *mut c_void);

/// # Safety
/// Non-null strings must be readable, NUL-terminated UTF-8. Non-null options and
/// control pointers must remain valid for the call. The callback must not unwind.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brush_train_and_save(
    dataset_path: *const c_char,
    options: *const BrushTrainOptions,
    control: *const BrushTrainControl,
    progress_callback: Option<BrushProgressCallback>,
    user_data: *mut c_void,
) -> BrushExitCode {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(options) = (unsafe { options.as_ref() }) else {
            return BrushExitCode::Error;
        };
        let default_control = BrushTrainControl::default();
        let control = unsafe { control.as_ref() }.unwrap_or(&default_control);
        let (Some(dataset), Some(output), Some(name)) = (unsafe {
            (
                utf8(dataset_path),
                utf8(options.output_path),
                utf8(options.export_name),
            )
        }) else {
            return BrushExitCode::Error;
        };
        run_training(dataset, output, name, options, control, |event| {
            if let Some(callback) = progress_callback {
                callback(event, user_data);
            }
        })
        .unwrap_or(BrushExitCode::Error)
    }))
    .unwrap_or(BrushExitCode::Error)
}

unsafe fn utf8<'a>(value: *const c_char) -> Option<&'a str> {
    if value.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(value) }.to_str().ok()
}

fn train_config(
    options: &BrushTrainOptions,
    export_path: &Path,
    export_name: &str,
) -> Option<TrainStreamConfig> {
    if options.total_train_steps == 0
        || options.refine_every == 0
        || options.max_splats == 0
        || options.max_resolution == 0
        || options.sh_degree > 4
        || options.export_every == 0
        || !matches!(
            Path::new(export_name).components().next(),
            Some(Component::Normal(_))
        )
        || Path::new(export_name).file_name()?.to_str()? != export_name
        || !export_name.ends_with(".ply")
    {
        return None;
    }
    let mut config = TrainStreamConfig::default();
    config.train_config.total_train_iters = options.total_train_steps;
    config.train_config.refine_every = options.refine_every;
    config.train_config.max_splats = options.max_splats;
    config.load_config.max_resolution = options.max_resolution;
    config.load_config.max_frames =
        (options.max_frames != 0).then_some(options.max_frames as usize);
    config.load_config.max_scene_batch_cache_size = options.max_scene_batch_cache_bytes;
    config.model_config.sh_degree = options.sh_degree;
    config.process_config.export_every = options.export_every;
    config.process_config.export_path = export_path.to_str()?.to_owned();
    config.process_config.export_name = export_name.to_owned();
    config.process_config.eval_save_to_disk = false;
    Some(config)
}

fn run_training(
    dataset: &str,
    output: &str,
    name: &str,
    options: &BrushTrainOptions,
    control: &BrushTrainControl,
    mut emit: impl FnMut(BrushProgressEvent),
) -> Option<BrushExitCode> {
    if dataset.is_empty() || output.is_empty() {
        return None;
    }
    if control.cancelled.load(Relaxed) {
        return Some(BrushExitCode::Cancelled);
    }
    let dataset = fs::canonicalize(dataset).ok()?;
    let output = dataset.parent()?.join(output);
    let mut config = train_config(options, &output, name)?;
    fs::create_dir_all(&output).ok()?;
    let staging = tempfile::tempdir_in(&output).ok()?;
    config.process_config.export_path = staging.path().to_str()?.to_owned();
    let publish_checkpoints = name.contains("{iter}");
    if !publish_checkpoints {
        config.process_config.export_name = "{iter}.ply".to_owned();
    }
    let final_export = checkpoint_path(
        staging.path(),
        &config.process_config.export_name,
        options.total_train_steps,
    );
    let output_file = checkpoint_path(&output, name, options.total_train_steps);
    let mut event = BrushProgressEvent {
        kind: BrushProgressKind::Starting,
        iter: 0,
        total_iters: options.total_train_steps,
        splat_count: 0,
    };
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .ok()?;
    runtime.block_on(async {
        emit(event);
        if !wait_for_control(control, event, &mut emit, None).await {
            return Some(BrushExitCode::Cancelled);
        }
        let device = DEVICE.get_or_init(burn_init_setup).await.clone();
        let source = DataSource::Path(dataset.to_str()?.to_owned());
        let mut process = create_process_with_device(source, device, async move |_| Some(config));
        let mut done = false;
        let mut last_step = None;
        loop {
            if !wait_for_control(control, event, &mut emit, last_step).await {
                return Some(BrushExitCode::Cancelled);
            }
            let message = tokio::select! {
                biased;
                _ = tokio::time::sleep(CONTROL_INTERVAL) => continue,
                message = process.stream.next() => message,
            };
            let Some(message) = message else { break };
            last_step = None;
            match message.ok()? {
                ProcessMessage::StartLoading {
                    training: false, ..
                } => return None,
                ProcessMessage::SplatsUpdated { num_splats, .. } => event.splat_count = num_splats,
                ProcessMessage::TrainMessage(TrainMessage::TrainStep { iter, .. }) => {
                    event.kind = BrushProgressKind::TrainingStep;
                    event.iter = iter;
                    emit(event);
                    last_step = Some(Instant::now());
                }
                ProcessMessage::TrainMessage(TrainMessage::DoneTraining) => done = true,
                _ => {}
            }
        }
        if !done {
            return None;
        }
        event.kind = BrushProgressKind::Exporting;
        emit(event);
        if !wait_for_control(control, event, &mut emit, None).await {
            return Some(BrushExitCode::Cancelled);
        }
        publish_exports(
            staging.path(),
            &final_export,
            &output_file,
            publish_checkpoints,
        )
        .ok()?;
        event.kind = BrushProgressKind::Done;
        emit(event);
        Some(BrushExitCode::Success)
    })
}

async fn wait_for_control(
    control: &BrushTrainControl,
    mut event: BrushProgressEvent,
    emit: &mut impl FnMut(BrushProgressEvent),
    last_step: Option<Instant>,
) -> bool {
    let mut was_paused = false;
    loop {
        if control.cancelled.load(Relaxed) {
            return false;
        }
        if control.paused.load(Relaxed) {
            if !was_paused {
                event.kind = BrushProgressKind::Paused;
                emit(event);
                was_paused = true;
            }
            tokio::time::sleep(CONTROL_INTERVAL).await;
            continue;
        }
        let remaining = last_step.map_or(Duration::ZERO, |time| {
            Duration::from_millis(control.throttle_ms.load(Relaxed).into())
                .saturating_sub(time.elapsed())
        });
        if remaining.is_zero() {
            return true;
        }
        tokio::time::sleep(remaining.min(CONTROL_INTERVAL)).await;
    }
}

fn checkpoint_path(directory: &Path, name: &str, steps: u32) -> PathBuf {
    let width = steps.to_string().len();
    directory.join(name.replace("{iter}", &format!("{steps:0width$}")))
}

fn publish_exports(
    staging: &Path,
    final_export: &Path,
    output_file: &Path,
    publish_checkpoints: bool,
) -> std::io::Result<()> {
    let metadata = final_export.metadata()?;
    if !metadata.is_file() || metadata.len() == 0 {
        return Err(std::io::Error::other(
            "Brush did not write a non-empty final PLY",
        ));
    }
    if publish_checkpoints {
        for entry in staging.read_dir()? {
            let entry = entry?;
            if entry.path() != final_export {
                fs::rename(entry.path(), output_file.with_file_name(entry.file_name()))?;
            }
        }
    }
    fs::rename(final_export, output_file)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ptr::null;

    fn options() -> BrushTrainOptions {
        BrushTrainOptions {
            total_train_steps: 10,
            refine_every: 2,
            max_splats: 20_000,
            max_resolution: 480,
            max_frames: 24,
            max_scene_batch_cache_bytes: 32 << 20,
            sh_degree: 1,
            export_every: 5,
            output_path: null(),
            export_name: null(),
        }
    }

    #[test]
    fn maps_options_and_rejects_invalid_exports() {
        let output = Path::new("/output");
        let mut options = options();
        let config = train_config(&options, output, "splat_{iter}.ply").unwrap();
        assert_eq!(config.train_config.total_train_iters, 10);
        assert_eq!(config.train_config.refine_every, 2);
        assert_eq!(config.train_config.max_splats, 20_000);
        assert_eq!(config.load_config.max_resolution, 480);
        assert_eq!(config.load_config.max_frames, Some(24));
        assert_eq!(config.load_config.max_scene_batch_cache_size, 32 << 20);
        assert_eq!(config.model_config.sh_degree, 1);
        assert_eq!(config.process_config.export_every, 5);
        assert_eq!(config.process_config.export_path, "/output");
        assert_eq!(config.process_config.export_name, "splat_{iter}.ply");
        assert!(!config.process_config.eval_save_to_disk);

        options.max_frames = 0;
        assert!(
            train_config(&options, output, "splat.ply")
                .unwrap()
                .load_config
                .max_frames
                .is_none()
        );
        assert!(train_config(&options, output, "../splat.ply").is_none());
        options.export_every = 0;
        assert!(train_config(&options, output, "splat.ply").is_none());
    }

    #[test]
    fn requires_a_fresh_nonempty_final_ply() {
        let output = tempfile::tempdir().unwrap();
        let staging = tempfile::tempdir_in(output.path()).unwrap();
        let final_export = checkpoint_path(staging.path(), "splat_{iter}.ply", 10);
        let published = output.path().join("splat_10.ply");
        fs::write(&published, b"stale").unwrap();
        assert!(publish_exports(staging.path(), &final_export, &published, true).is_err());
        fs::write(&final_export, []).unwrap();
        assert!(publish_exports(staging.path(), &final_export, &published, true).is_err());
        fs::write(staging.path().join("splat_05.ply"), b"earlier").unwrap();
        fs::write(&final_export, b"final").unwrap();
        publish_exports(staging.path(), &final_export, &published, true).unwrap();
        assert_eq!(fs::read(published).unwrap(), b"final");
        assert_eq!(
            fs::read(output.path().join("splat_05.ply")).unwrap(),
            b"earlier"
        );
    }

    #[tokio::test]
    async fn reports_pausing_and_cancels_without_waiting_out_throttle() {
        let control = brush_train_control_new();
        unsafe {
            brush_train_control_set_paused(control, true);
            brush_train_control_set_throttle_ms(control, u32::MAX);
        }
        let event = BrushProgressEvent {
            kind: BrushProgressKind::TrainingStep,
            iter: 5,
            total_iters: 10,
            splat_count: 500,
        };
        let mut emitted = 0;
        let resume = wait_for_control(
            unsafe { &*control },
            event,
            &mut |event| {
                assert!(matches!(event.kind, BrushProgressKind::Paused));
                assert_eq!(
                    (event.iter, event.total_iters, event.splat_count),
                    (5, 10, 500)
                );
                emitted += 1;
                unsafe { brush_train_control_cancel(control) };
            },
            Some(Instant::now()),
        )
        .await;
        assert!(!resume);
        assert_eq!(emitted, 1);
        unsafe { brush_train_control_free(control) };
    }

    #[test]
    fn rejects_null_abi_inputs() {
        assert_eq!(
            unsafe { brush_train_and_save(null(), null(), null(), None, std::ptr::null_mut()) },
            BrushExitCode::Error,
        );
    }
}
