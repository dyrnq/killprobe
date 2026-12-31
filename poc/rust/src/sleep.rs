// 最小 Rust 程序:什么都不做,只是睡。
//
// Rust std **不注册** SIGTERM handler —— 默认动作就是终止。
// 所以:
//   - 不在 namespace init 位置 → SIGTERM 立刻杀死它
//   - 是 namespace init(容器 PID 1) → 内核丢弃 SIGTERM → 只有 SIGKILL 杀得掉
use std::thread;
use std::time::Duration;

fn main() {
    eprintln!("[rust] sleeping, waiting for SIGTERM");
    loop {
        thread::sleep(Duration::from_secs(3600));
    }
}
