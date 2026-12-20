use std::{io, path::PathBuf};
use tokio::io::AsyncRead;

#[derive(Debug, thiserror::Error)]
pub enum PickFileError {
    #[error("No file was selected")]
    NoFileSelected,
    #[error("No directory was selected")]
    NoDirectorySelected,
    #[error("IO error while saving file.")]
    IoError(#[from] io::Error),
}

pub struct PickedFile<R: AsyncRead + Unpin> {
    pub name: String,
    pub reader: R,
}

fn unsupported() -> PickFileError {
    io::Error::new(
        io::ErrorKind::Unsupported,
        "BrushIOS does not provide file dialogs",
    )
    .into()
}

pub async fn pick_file() -> Result<PickedFile<impl AsyncRead + Unpin>, PickFileError> {
    Err::<PickedFile<&'static [u8]>, _>(unsupported())
}

pub async fn pick_directory() -> Result<PathBuf, PickFileError> {
    Err(unsupported())
}

pub async fn save_file(_default_name: &str, _data: Vec<u8>) -> Result<(), PickFileError> {
    Err(unsupported())
}
