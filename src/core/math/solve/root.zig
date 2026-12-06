//! solve：非线性方程组 / 最小二乘（草图约束和装配运动学共用，见 docs/design/mech.md）。
//! - `Matrix`：稠密矩阵（行主序 f64）；
//! - `PivotedQr` / `MinNorm`：列主元 QR、秩、最小二乘和最小范数解；
//! - `solve`（牛顿 / DogLeg / LM）和 `analyze`（自由度、冗余、矛盾）；
//! - `sparse`：稀疏雅可比（CSR）+ LSQR 的高斯–牛顿（上千个约束的草图实时拖动）。
const matrix = @import("matrix.zig");
const qr = @import("qr.zig");
const nonlinear = @import("nonlinear.zig");
pub const sparse = @import("sparse.zig");
pub const Matrix = matrix.Matrix;
pub const dot = matrix.dot;
pub const norm = matrix.norm;
pub const normInf = matrix.normInf;
pub const PivotedQr = qr.PivotedQr;
pub const MinNorm = qr.MinNorm;
pub const Method = nonlinear.Method;
pub const Options = nonlinear.Options;
pub const Status = nonlinear.Status;
pub const Result = nonlinear.Result;
pub const Analysis = nonlinear.Analysis;
pub const solve = nonlinear.solve;
pub const analyze = nonlinear.analyze;

test {
    _ = matrix;
    _ = qr;
    _ = nonlinear;
    _ = sparse;
}
