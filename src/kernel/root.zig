//! kernel：插件内核（docs/design/plugins.md）。作用域和可撤销的副作用、类型化的事件、编译期插件表和生命周期。
const scope = @import("scope.zig");
const event = @import("event.zig");
const app = @import("app.zig");

pub const Scope = scope.Scope;

pub const Event = event.Event;
pub const Mode = event.Mode;
pub const Next = event.Next;
pub const Bus = event.Bus;
pub const ListenerId = event.ListenerId;
pub const OnOptions = event.OnOptions;

pub const App = app.App;
pub const Ctx = app.Ctx;
pub const Kernel = app.Kernel;
pub const Optional = app.Optional;
pub const Status = app.Status;

test {
    _ = scope;
    _ = event;
    _ = app;
}
