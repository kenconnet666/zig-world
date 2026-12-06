# STEP 样例

`occ_parts.step`：用 OpenCascade 8.0（Python 绑定 cadquery-ocp）生成的 AP214 文件，给 STEP 读入（`src/physics/cad/step/read.zig`）做「别的软件写的文件」的回归测试。
内容和 OpenCascade 算的体积（`BRepGProp.VolumeProperties`，精度 1e-9）：

| 实体 | 做法 | 体积（mm³） |
| --- | --- | --- |
| 块 | 40×20×10 的长方体减去中间 r = 4 的通孔，一条竖棱倒 r = 3 | 7478.031 |
| 球 | 球心 (80, 0, 0)、r = 5（一个面，只有顶点环） | 523.5988 |
| 环 | 中心 (0, 60, 0)、R = 8、r = 2 | 631.6547 |
| 圆台 | 底面 (60, 60, 0)、r 6 → 2、高 10 | 544.5427 |

用到的实体：CIRCLE、LINE、B_SPLINE_CURVE（有理的复合实例）、SEAM_CURVE / SURFACE_CURVE、PLANE、CYLINDRICAL / CONICAL / SPHERICAL / TOROIDAL_SURFACE、VERTEX_LOOP。
