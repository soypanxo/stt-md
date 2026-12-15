use anyhow::{anyhow, Context, Result};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{Device, SampleFormat, Stream, StreamConfig, SupportedStreamConfig};
use crossbeam_channel::Sender;

pub struct MicCapture {
    _stream: Stream,
    pub sample_rate: u32,
    pub channels: u16,
}

// cpal::Stream is !Send on macOS but we keep it pinned to the thread that
// constructed it (the controller thread). Same trick as stt-tomi.
unsafe impl Send for MicCapture {}

impl MicCapture {
    /// Opens the default input with its default format. If macOS refuses
    /// that format, tries the other formats the device lists, and then the
    /// other inputs: a meeting recorded on another mic beats one not
    /// recorded at all. Seen in an app left open for days, while the
    /// AirPods switched modes during a call: the default format it read was
    /// one the device would no longer take.
    pub fn start(audio_tx: Sender<Vec<f32>>) -> Result<Self> {
        let host = cpal::default_host();
        let default = host
            .default_input_device()
            .context("no default input device available")?;
        let default_name = device_name(&default);

        let mut first_err = None;
        for config in candidate_configs(&default) {
            match Self::open(&default, config, audio_tx.clone()) {
                Ok(mic) => return Ok(mic),
                Err(e) => {
                    eprintln!("[mic] {default_name}: {e:#}");
                    first_err.get_or_insert(e);
                }
            }
        }

        let others = host.input_devices().map(|d| d.collect::<Vec<_>>()).unwrap_or_default();
        for device in others.iter().filter(|d| device_name(d) != default_name) {
            let name = device_name(device);
            let Ok(config) = device.default_input_config() else { continue };
            match Self::open(device, config, audio_tx.clone()) {
                Ok(mic) => {
                    eprintln!("[mic] {default_name} would not open; recording from {name}");
                    return Ok(mic);
                }
                Err(e) => eprintln!("[mic] {name}: {e:#}"),
            }
        }

        Err(first_err.unwrap_or_else(|| anyhow!("{default_name} has no input config")))
    }

    fn open(device: &Device, supported: SupportedStreamConfig, audio_tx: Sender<Vec<f32>>) -> Result<Self> {
        let sample_rate = supported.sample_rate().0;
        let channels = supported.channels();
        let format = supported.sample_format();
        let config: StreamConfig = supported.into();

        let err_fn = |err| eprintln!("[mic] stream error: {err}");

        let stream = match format {
            SampleFormat::F32 => device.build_input_stream(
                &config,
                move |data: &[f32], _| {
                    let _ = audio_tx.send(data.to_vec());
                },
                err_fn,
                None,
            ),
            SampleFormat::I16 => device.build_input_stream(
                &config,
                move |data: &[i16], _| {
                    let v = data
                        .iter()
                        .map(|s| (*s as f32) / (i16::MAX as f32))
                        .collect();
                    let _ = audio_tx.send(v);
                },
                err_fn,
                None,
            ),
            SampleFormat::U16 => device.build_input_stream(
                &config,
                move |data: &[u16], _| {
                    let v = data
                        .iter()
                        .map(|s| ((*s as f32) - 32768.0) / 32768.0)
                        .collect();
                    let _ = audio_tx.send(v);
                },
                err_fn,
                None,
            ),
            other => anyhow::bail!("unsupported sample format: {other:?}"),
        }
        .with_context(|| format!("{channels} ch at {sample_rate} Hz {format:?}"))?;

        stream.play()?;

        Ok(Self {
            _stream: stream,
            sample_rate,
            channels,
        })
    }
}

fn device_name(device: &Device) -> String {
    device.name().unwrap_or_else(|_| "unnamed input".into())
}

/// The default format first, then every other one the device lists, at
/// each range's top rate, without repeats.
fn candidate_configs(device: &Device) -> Vec<SupportedStreamConfig> {
    let mut configs: Vec<SupportedStreamConfig> = device.default_input_config().into_iter().collect();
    if let Ok(ranges) = device.supported_input_configs() {
        for range in ranges {
            let config = range.with_max_sample_rate();
            let seen = configs.iter().any(|c| {
                c.sample_rate() == config.sample_rate()
                    && c.channels() == config.channels()
                    && c.sample_format() == config.sample_format()
            });
            if !seen {
                configs.push(config);
            }
        }
    }
    configs
}
