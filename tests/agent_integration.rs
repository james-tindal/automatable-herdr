//! Exercises the real agent socket against Herdr's patched native GPUI.
use gpui::{prelude::*, *};
use serde_json::{Value, json};
use std::{
    cell::{Cell, RefCell},
    io::{BufRead, BufReader, Write},
    os::unix::net::UnixStream,
    rc::Rc,
    sync::Arc,
    time::Duration,
};

struct CachedScene {
    observations: Rc<Cell<usize>>,
    paints: Rc<Cell<usize>>,
    keys: Rc<RefCell<Vec<Keystroke>>>,
    focus: FocusHandle,
    image: Arc<RenderImage>,
}

impl Render for CachedScene {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        let observations = self.observations.clone();
        let paints = self.paints.clone();
        let keys = self.keys.clone();
        div().id("cached-target").size_full().bg(rgb(0x123456))
            .track_focus(&self.focus)
            .on_key_down(move |event, _, _| keys.borrow_mut().push(event.keystroke.clone()))
            .child("cached text")
            .child(img(self.image.clone()).absolute().left(px(4.)).top(px(4.)).size(px(12.)))
            .child(
            canvas(
                |_, _, _| {},
                move |_, _, window, cx| {
                    paints.set(paints.get() + 1);
                    let observations = observations.clone();
                    window.on_mouse_event(|_: &MouseDownEvent, phase, _, cx| {
                        if phase == DispatchPhase::Capture { cx.stop_propagation(); }
                    });
                    window.observe_mouse_event(move |_: &MouseDownEvent, _, _| {
                        observations.set(observations.get() + 1);
                    });
                    // Herdr's terminal shapes a run, moves its clusters to cell boundaries,
                    // then paints it directly rather than through a GPUI text element.
                    let run = TextRun { len: 3, font: font("Menlo"), color: rgb(0xffffff).into(), ..Default::default() };
                    let line = window.text_system().shape_line("ABC".into(), px(14.), &[run], None)
                        .with_cell_positions(&[(0, px(0.)), (1, px(18.)), (2, px(36.))], px(54.));
                    line.paint(point(px(22.), px(40.)), px(20.), TextAlign::Left, None, window, cx).unwrap();
                },
            ).size_full(),
        )
    }
}

struct Root {
    child: Entity<CachedScene>,
    prefix: bool,
}

impl Render for Root {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        div().size_full().when(self.prefix, |this| {
            this.child(div().id("prefix").absolute().size(px(1.)))
        }).child(self.child.clone().cached(StyleRefinement::default().size_full()))
    }
}

fn request(stream: &mut UnixStream, request: Value) -> Value {
    for _ in 0..10 {
        writeln!(stream, "{request}").unwrap();
        let mut line = String::new();
        BufReader::new(&mut *stream).read_line(&mut line).unwrap();
        let response: Value = serde_json::from_str(&line).unwrap();
        if let Some(ok) = response.get("ok") {
            return ok.clone();
        }
        assert_eq!(response["error"]["kind"], "warming", "agent request failed: {response}");
        std::thread::sleep(Duration::from_millis(100));
    }
    panic!("agent did not finish warming: {request}")
}

fn main() {
    let dir = std::env::temp_dir().join(format!("herdr-agent-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let socket = dir.join("agent.sock");
    unsafe { std::env::set_var("GPUI_AGENT_SOCKET", &socket) };
    let image_path = dir.join("capture.png");
    gpui_platform::application().run(move |cx| {
        gpui_agent::init(cx);
        let observations = Rc::new(Cell::new(0));
        let paints = Rc::new(Cell::new(0));
        let keys = Rc::new(RefCell::new(Vec::new()));
        let focus = cx.focus_handle();
        let image = image::RgbaImage::from_pixel(4, 4, image::Rgba([0, 0, 255, 255]));
        let image = Arc::new(RenderImage::new(smallvec::smallvec![image::Frame::new(image)]));
        let window = cx.open_window(
            WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(Bounds::new(point(px(0.), px(0.)), size(px(120.), px(80.))))),
                show: false,
                focus: false,
                titlebar: None,
                ..Default::default()
            },
            |_, cx| {
                let child = cx.new(|_| CachedScene {
                    observations: observations.clone(), paints: paints.clone(),
                    keys: keys.clone(), focus: focus.clone(), image,
                });
                cx.new(|_| Root { child, prefix: false })
            },
        ).unwrap();
        cx.update_window(window.into(), |_, window, cx| {
            window.focus(&focus, cx);
            window.draw(cx).clear(cx);
        }).unwrap();
        let id = AnyWindowHandle::from(window).window_id().as_u64();
        let (send, receive) = std::sync::mpsc::channel::<Result<(), String>>();
        let (commands, pending) = std::sync::mpsc::channel::<(String, std::sync::mpsc::Sender<usize>)>();
        std::thread::spawn(move || {
            let result = std::panic::catch_unwind(|| {
                let mut stream = UnixStream::connect(socket).unwrap();
                stream.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
                // The first tree request enables recording. A hidden window needs a later
                // request after the agent's stall timeout to force its pending frame.
                let tree = request(&mut stream, json!({"cmd":"tree", "window":id}));
                let nodes = tree["nodes"].as_array().unwrap();
                let target_before = nodes.iter().position(|n| n["id"] == "cached-target").unwrap();
                assert!(tree["texts"].as_array().unwrap().iter().any(|t| t["text"] == "cached text"));
                let (reply, answer) = std::sync::mpsc::channel();
                commands.send(("reuse".into(), reply)).unwrap();
                assert_eq!(answer.recv_timeout(Duration::from_secs(10)).unwrap(), 0, "cache must reuse paint");
                let tree = request(&mut stream, json!({"cmd":"tree", "window":id}));
                let nodes = tree["nodes"].as_array().unwrap();
                let target_after = nodes.iter().position(|n| n["id"] == "cached-target").unwrap();
                assert!(target_after > target_before, "prefix must shift cached node indices");
                assert!(nodes.iter().any(|n| n["id"] == "prefix"));
                for node in nodes {
                    if let Some(parent) = node["parent"].as_u64() {
                        assert!((parent as usize) < nodes.len(), "parent index must refer to this frame");
                    }
                }
                assert!(tree["texts"].as_array().unwrap().iter().any(|t| t["text"] == "cached text"));
                let cell_text = tree["texts"].as_array().unwrap().iter().find(|t| t["text"] == "ABC").expect("terminal-style text must be recorded");
                let mut owner = cell_text["node"].as_u64().unwrap() as usize;
                while owner != target_after {
                    let parent = nodes[owner]["parent"].as_u64().expect("cell text must descend from cached target") as usize;
                    assert!(parent < owner, "parent must precede child");
                    owner = parent;
                }
                assert_eq!(cell_text["bounds"]["x"], 22.);
                assert_eq!(cell_text["bounds"]["y"], 40.);
                assert_eq!(cell_text["bounds"]["w"], 54.);
                assert_eq!(cell_text["bounds"]["h"], 20.);
                let shot = request(&mut stream, json!({"cmd":"screenshot", "window":id, "path":image_path}));
                let image = image::open(&image_path).unwrap().to_rgba8();
                assert_eq!(image.width() as u64, shot["width"].as_u64().unwrap());
                assert_eq!(image.height() as u64, shot["height"].as_u64().unwrap());
                assert_eq!(image.get_pixel(image.width() - 2, image.height() - 2).0, [0x12, 0x34, 0x56, 255]);
                let scale = tree["scale"].as_f64().unwrap();
                assert_eq!(image.get_pixel((8. * scale) as u32, (8. * scale) as u32).0, [255, 0, 0, 255], "cached image must survive reuse");
                let result = request(&mut stream, json!({"cmd":"input", "window":id, "events":[{"type":"mouse_down", "x":10., "y":10.}]}));
                assert_eq!(result["handled"], json!([true]), "capture must stop propagation");
                let again = request(&mut stream, json!({"cmd":"tree", "window":id}));
                assert!(again["texts"].as_array().unwrap().iter().any(|t| t["text"] == "cached text"));
                request(&mut stream, json!({"cmd":"input", "window":id, "events":[{"type":"mouse_down", "x":10., "y":10.}, {"type":"text", "text":"Aé", "keys":true}, {"type":"key", "keystroke":"alt-x"}]}));
                let (reply, answer) = std::sync::mpsc::channel();
                commands.send(("resize".into(), reply)).unwrap();
                answer.recv_timeout(Duration::from_secs(10)).unwrap();
                let windows = request(&mut stream, json!({"cmd":"windows"}));
                let info = windows.as_array().unwrap().iter().find(|w| w["window"] == id).unwrap();
                let shot = request(&mut stream, json!({"cmd":"screenshot", "window":id, "path":image_path}));
                let image = image::open(&image_path).unwrap().to_rgba8();
                let scale = info["scale"].as_f64().unwrap();
                assert_eq!(image.width() as u64, shot["width"].as_u64().unwrap());
                assert_eq!(image.height() as u64, shot["height"].as_u64().unwrap());
                assert_eq!(image.width(), (info["width"].as_f64().unwrap() * scale).round() as u32);
                assert_eq!(image.height(), (info["height"].as_f64().unwrap() * scale).round() as u32);
                assert!(info["width"].as_f64().unwrap() > 120., "window must resize");
                assert_eq!(image.get_pixel(image.width() - 2, image.height() - 2).0, [0x12, 0x34, 0x56, 255]);
            });
            send.send(result.map_err(|e| format!("{e:?}"))).unwrap();
        });
        cx.spawn(async move |cx| {
            loop {
                while let Ok((command, reply)) = pending.try_recv() {
                    let before = paints.get();
                    match command.as_str() {
                        "reuse" => {
                            window.update(cx, |root, _, cx| { root.prefix = true; cx.notify(); }).unwrap();
                            cx.update_window(window.into(), |_, window, cx| {
                                window.draw(cx).clear(cx);
                                window.draw(cx).clear(cx);
                                window.draw(cx).clear(cx);
                            }).unwrap();
                        }
                        "resize" => {
                            cx.update_window(window.into(), |_, window, cx| {
                                window.resize(size(px(180.), px(100.)));
                                window.draw(cx).clear(cx);
                            }).unwrap();
                        }
                        _ => panic!("unknown command {command}"),
                    }
                    reply.send(paints.get() - before).unwrap();
                }
                match receive.try_recv() {
                    Ok(result) => {
                        assert!(result.is_ok(), "socket client failed: {result:?}");
                        assert_eq!(observations.get(), 2, "cached mouse observer must receive each agent event once");
                        let keys = keys.borrow();
                        assert_eq!(keys.len(), 3, "agent input must dispatch three keystrokes: {keys:?}");
                        assert_eq!(keys[0].key_char.as_deref(), Some("A"));
                        assert!(keys[0].modifiers.shift);
                        assert_eq!(keys[1].key_char.as_deref(), Some("é"));
                        assert!(keys[2].modifiers.alt);
                        #[cfg(target_os = "macos")]
                        assert!(keys.iter().all(|key| key.unshifted_key.is_none() && key.option_side.is_none()));
                        cx.update(|cx| cx.quit());
                        break;
                    }
                    Err(std::sync::mpsc::TryRecvError::Empty) => cx.background_executor().timer(Duration::from_millis(10)).await,
                    Err(error) => panic!("socket client disconnected: {error}"),
                }
            }
        }).detach();
    });
    std::fs::remove_dir_all(dir).unwrap();
}
