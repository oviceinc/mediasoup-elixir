mod atoms;
mod consumer;
mod data_consumer;
mod data_producer;
mod json_serde;
mod logger;
mod macros;
mod pipe_transport;
mod plain_transport;
mod producer;
mod resource;
mod router;
mod supported_rtp_capabilities;
mod task;
mod term_box;
mod webrtc_server;
mod webrtc_transport;
mod worker;

use crate::resource::DisposableResourceWrapper;
use crate::term_box::TermBox;

use futures_lite::{future, FutureExt};
use rustler::{Atom, Encoder, Env, LocalPid, NifResult, OwnedEnv};
use std::any::Any;
use std::panic::AssertUnwindSafe;

/// Messages arrive in the order of these calls, so that the last event tells the current state.
pub fn send_msg_from_other_thread<T>(pid: LocalPid, value: T)
where
    T: rustler::Encoder + Send + 'static,
{
    let mut my_env = OwnedEnv::new();
    task::run_in_order(move || {
        let _ = my_env.send_and_clear(&pid, |env| value.encode(env));
    });
}

fn panic_message(payload: &(dyn Any + Send)) -> &str {
    if let Some(message) = payload.downcast_ref::<&str>() {
        message
    } else if let Some(message) = payload.downcast_ref::<String>() {
        message
    } else {
        "unknown"
    }
}

/// Runs `future` in the background, and sends its result to the calling process.
///
/// The mediasoup crate panics on some invalid parameters, such as RTP header extensions
/// with an unsupported URI. This is returned as an error. Otherwise, the executor would drop
/// the task and the caller would never get an answer.
pub fn send_async_nif_result_with_from<T, Fut>(
    env: Env,
    from: rustler::Term,
    future: Fut,
) -> NifResult<Atom>
where
    T: Encoder,
    Fut: future::Future<Output = Result<T, String>> + Send + 'static,
{
    let pid = env.pid();
    let mut my_env = OwnedEnv::new();

    let from = TermBox::new(from);
    task::spawn(async move {
        // The future is not used again after a panic.
        let result = AssertUnwindSafe(future)
            .catch_unwind()
            .await
            .unwrap_or_else(|payload| {
                Err(format!("mediasoup panicked: {}", panic_message(&*payload)))
            });

        let _ = my_env.send_and_clear(&pid, |env| {
            (atoms::mediasoup_async_nif_result(), from.get(env), result).encode(env)
        });
    })
    .detach();

    Ok(atoms::ok())
}

rustler::init!("Elixir.Mediasoup.Nif");
