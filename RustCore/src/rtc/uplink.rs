use super::*;
use std::time::Duration;
use tokio::time::{sleep_until, timeout};
use webrtc::{
    media::Sample,
    rtcp::payload_feedbacks::{
        full_intra_request::FullIntraRequest, picture_loss_indication::PictureLossIndication,
    },
    rtp::{
        codecs::h264::H264Payloader,
        packetizer::{new_packetizer, Packetizer},
        sequence::new_random_sequencer,
    },
    rtp_transceiver::rtp_sender::RTCRtpSender,
    track::track_local::{
        track_local_static_rtp::TrackLocalStaticRTP,
        track_local_static_sample::TrackLocalStaticSample, TrackLocalWriter,
    },
};

pub(super) async fn feedback(sender: Arc<RTCRtpSender>, video: Option<&Arc<State>>) -> Result<()> {
    loop {
        let (reports, _) = sender.read_rtcp().await?;
        if let Some(link) = video {
            if reports.iter().any(|report| {
                report.as_any().is::<PictureLossIndication>()
                    || report.as_any().is::<FullIntraRequest>()
            }) {
                link.refresh.store(true, Release);
            }
        }
    }
}

const PERIOD: Duration = Duration::from_millis(20);

pub(super) async fn sound(
    mut frames: mpsc::Receiver<Voice>,
    track: Arc<TrackLocalStaticSample>,
    link: &State,
) -> Result<()> {
    let mut next = Instant::now();
    while let Some(frame) = frames.recv().await {
        if !link.owns(frame.id) {
            continue;
        }
        // Match the media clock when a hardware tap supplies several packets
        // together. Recover from jitter without changing pitch or deleting PCM.
        if next > Instant::now() {
            sleep_until(next.into()).await;
        }
        if !link.owns(frame.id) {
            continue;
        }
        if frame.added.elapsed() > Duration::from_secs(1) {
            return Err("stale input".into());
        }
        let interval = PERIOD - Duration::from_millis(frames.len().saturating_sub(4).min(6) as u64);
        next = next.max(Instant::now() - Duration::from_millis(4)) + interval;
        let sample = Sample {
            data: frame.data,
            duration: PERIOD,
            ..Default::default()
        };
        timeout(Duration::from_millis(450), track.write_sample(&sample)).await??;
        link.speech_sent.fetch_add(1, Relaxed);
    }
    Ok(())
}

pub(super) async fn picture(
    mut frames: mpsc::Receiver<Picture>,
    track: Arc<TrackLocalStaticRTP>,
    link: &State,
) -> Result<()> {
    let mut splitter = new_packetizer(
        1150,
        0,
        0,
        Box::<H264Payloader>::default(),
        Box::new(new_random_sequencer()),
        90_000,
    );
    let start = Instant::now();
    while let Some(frame) = frames.recv().await {
        if !link.live() {
            break;
        }
        // Irregular screen samples must carry capture time, not queue time.
        let clock = (frame.sampled.saturating_duration_since(start).as_micros() * 9 / 100) as u32;
        let packets = splitter.packetize(&frame.data, 0)?;
        if packets.is_empty() {
            link.refresh.store(true, Release);
            continue;
        }
        // Bound each burst so an intra frame cannot monopolize the audio clock.
        for (index, mut packet) in packets.into_iter().enumerate() {
            if index > 0 && index % 8 == 0 {
                tokio::task::yield_now().await;
            }
            if !link.live() {
                return Ok(());
            }
            packet.header.timestamp = packet.header.timestamp.wrapping_add(clock);
            track.write_rtp(&packet).await?;
        }
        link.frames_sent.fetch_add(1, Relaxed);
    }
    Ok(())
}
