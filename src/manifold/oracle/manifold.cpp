// Manifold（C++ 版）的 C 接口：只给移植版做对照用（docs/design/manifold.md），移植完删。
// 网格用 MeshGL64（双精度顶点、只带位置），句柄是堆上的 manifold::Manifold。
#include <cstdint>
#include <vector>

#include "manifold/manifold.h"
#include "manifold/polygon.h"

using namespace manifold;

extern "C" {

typedef struct mf_manifold mf_manifold;

static mf_manifold *wrap(Manifold m) { return reinterpret_cast<mf_manifold *>(new Manifold(std::move(m))); }
static const Manifold &get(const mf_manifold *m) { return *reinterpret_cast<const Manifold *>(m); }

void mf_destroy(mf_manifold *m) { delete reinterpret_cast<Manifold *>(m); }

/// 三角形网格（顶点 xyz 双精度、三角形逆时针）建流形；坏的输入看 mf_status
mf_manifold *mf_from_mesh(const double *verts, uint32_t num_verts, const uint32_t *tris, uint32_t num_tris)
{
	MeshGL64 mesh;
	mesh.numProp = 3;
	mesh.vertProperties.assign(verts, verts + 3 * size_t(num_verts));
	mesh.triVerts.assign(tris, tris + 3 * size_t(num_tris));
	return wrap(Manifold(mesh));
}

mf_manifold *mf_tetrahedron(void) { return wrap(Manifold::Tetrahedron()); }
mf_manifold *mf_cube(double x, double y, double z, int center) { return wrap(Manifold::Cube(vec3(x, y, z), center != 0)); }
mf_manifold *mf_sphere(double radius, int segments) { return wrap(Manifold::Sphere(radius, segments)); }
mf_manifold *mf_cylinder(double height, double radius_low, double radius_high, int segments, int center)
{
	return wrap(Manifold::Cylinder(height, radius_low, radius_high, segments, center != 0));
}

/// 多边形（xy 成对，contour_sizes 是各条轮廓的点数）
static Polygons polygons(const double *xy, const uint32_t *contour_sizes, uint32_t num_contours)
{
	Polygons polys;
	size_t k = 0;
	for (uint32_t c = 0; c < num_contours; ++c)
	{
		SimplePolygon poly;
		for (uint32_t i = 0; i < contour_sizes[c]; ++i, ++k)
			poly.push_back(vec2(xy[2 * k], xy[2 * k + 1]));
		polys.push_back(poly);
	}
	return polys;
}

mf_manifold *mf_extrude(const double *xy, const uint32_t *contour_sizes, uint32_t num_contours, double height, int divisions, double twist_degrees, double scale_x, double scale_y)
{
	return wrap(Manifold::Extrude(polygons(xy, contour_sizes, num_contours), height, divisions, twist_degrees, vec2(scale_x, scale_y)));
}

mf_manifold *mf_revolve(const double *xy, const uint32_t *contour_sizes, uint32_t num_contours, int segments, double degrees)
{
	return wrap(Manifold::Revolve(polygons(xy, contour_sizes, num_contours), segments, degrees));
}

/// 带属性的 MeshGL64（每个顶点 num_prop 个数，前三个是位置）+ 合并表
mf_manifold *mf_from_meshgl(uint32_t num_prop, const double *props, uint32_t num_verts, const uint32_t *tris, uint32_t num_tris, const uint32_t *merge_from, const uint32_t *merge_to, uint32_t num_merge)
{
	MeshGL64 mesh;
	mesh.numProp = num_prop;
	mesh.vertProperties.assign(props, props + size_t(num_prop) * num_verts);
	mesh.triVerts.assign(tris, tris + 3 * size_t(num_tris));
	mesh.mergeFromVert.assign(merge_from, merge_from + num_merge);
	mesh.mergeToVert.assign(merge_to, merge_to + num_merge);
	return wrap(Manifold(mesh));
}

/// 导出的 MeshGL64 各数组的长度：属性个数、顶点、三角形、合并对、段数
void mf_meshgl_sizes(const mf_manifold *m, uint32_t *sizes)
{
	MeshGL64 mesh = get(m).GetMeshGL64();
	sizes[0] = uint32_t(mesh.numProp);
	sizes[1] = uint32_t(mesh.NumVert());
	sizes[2] = uint32_t(mesh.NumTri());
	sizes[3] = uint32_t(mesh.mergeFromVert.size());
	sizes[4] = uint32_t(mesh.runOriginalID.size());
}

/// 导出 MeshGL64（数组长度见 mf_meshgl_sizes；run_index 比段数多一个）
void mf_get_meshgl(const mf_manifold *m, double *props, uint32_t *tris, uint32_t *merge_from, uint32_t *merge_to, uint32_t *run_index, uint32_t *run_original_id)
{
	MeshGL64 mesh = get(m).GetMeshGL64();
	for (size_t i = 0; i < mesh.vertProperties.size(); ++i) props[i] = mesh.vertProperties[i];
	for (size_t i = 0; i < mesh.triVerts.size(); ++i) tris[i] = uint32_t(mesh.triVerts[i]);
	for (size_t i = 0; i < mesh.mergeFromVert.size(); ++i)
	{
		merge_from[i] = uint32_t(mesh.mergeFromVert[i]);
		merge_to[i] = uint32_t(mesh.mergeToVert[i]);
	}
	for (size_t i = 0; i < mesh.runIndex.size(); ++i) run_index[i] = uint32_t(mesh.runIndex[i]);
	for (size_t i = 0; i < mesh.runOriginalID.size(); ++i) run_original_id[i] = uint32_t(mesh.runOriginalID[i]);
}

/// 0 并、1 差、2 交
mf_manifold *mf_boolean(const mf_manifold *a, const mf_manifold *b, int op) { return wrap(get(a).Boolean(get(b), OpType(op))); }

/// 一组网格做同一种布尔（差：第一个减去其余的）
mf_manifold *mf_batch_boolean(const mf_manifold *const *list, uint32_t n, int op)
{
	std::vector<Manifold> ms;
	for (uint32_t i = 0; i < n; ++i) ms.push_back(get(list[i]));
	return wrap(Manifold::BatchBoolean(ms, OpType(op)));
}

/// 3×4 列主序变换（12 个数：三列旋转缩放 + 平移）
mf_manifold *mf_transform(const mf_manifold *m, const double *mat)
{
	mat3x4 t;
	for (int c = 0; c < 4; ++c)
		for (int r = 0; r < 3; ++r)
			t[c][r] = mat[3 * c + r];
	return wrap(get(m).Transform(t));
}

/// 用平面切成两半（out[0] 在法线一侧）
void mf_split_by_plane(const mf_manifold *m, double nx, double ny, double nz, double offset, mf_manifold **out)
{
	auto r = get(m).SplitByPlane(vec3(nx, ny, nz), offset);
	out[0] = wrap(r.first);
	out[1] = wrap(r.second);
}
mf_manifold *mf_trim_by_plane(const mf_manifold *m, double nx, double ny, double nz, double offset) { return wrap(get(m).TrimByPlane(vec3(nx, ny, nz), offset)); }
mf_manifold *mf_refine(const mf_manifold *m, int n) { return wrap(get(m).Refine(n)); }
mf_manifold *mf_refine_to_length(const mf_manifold *m, double length) { return wrap(get(m).RefineToLength(length)); }
mf_manifold *mf_simplify(const mf_manifold *m, double tolerance) { return wrap(get(m).Simplify(tolerance)); }
mf_manifold *mf_hull(const mf_manifold *m) { return wrap(get(m).Hull()); }
mf_manifold *mf_calculate_normals(const mf_manifold *m, int normal_idx, double min_sharp_angle) { return wrap(get(m).CalculateNormals(normal_idx, min_sharp_angle)); }
mf_manifold *mf_hull_points(const double *pts, uint32_t n)
{
	std::vector<vec3> v;
	for (uint32_t i = 0; i < n; ++i) v.push_back(vec3(pts[3 * i], pts[3 * i + 1], pts[3 * i + 2]));
	return wrap(Manifold::Hull(v));
}

/// 拆成不连通的几块：返回块数，最多写 max 个句柄
uint32_t mf_decompose(const mf_manifold *m, mf_manifold **out, uint32_t max)
{
	auto parts = get(m).Decompose();
	for (size_t i = 0; i < parts.size() && i < max; ++i) out[i] = wrap(parts[i]);
	return uint32_t(parts.size());
}

/// 多边形平铺写出：返回轮廓数；sizes 每条轮廓的点数、xy 点（各最多 max_contours / max_points）
static uint32_t flatten(const Polygons &polys, uint32_t *sizes, uint32_t max_contours, double *xy, uint32_t max_points)
{
	size_t k = 0;
	for (size_t c = 0; c < polys.size(); ++c)
	{
		if (c < max_contours) sizes[c] = uint32_t(polys[c].size());
		for (const vec2 &p : polys[c])
		{
			if (k < max_points)
			{
				xy[2 * k] = p.x;
				xy[2 * k + 1] = p.y;
			}
			++k;
		}
	}
	return uint32_t(polys.size());
}
uint32_t mf_slice(const mf_manifold *m, double height, uint32_t *sizes, uint32_t max_contours, double *xy, uint32_t max_points) { return flatten(get(m).Slice(height), sizes, max_contours, xy, max_points); }
uint32_t mf_project(const mf_manifold *m, uint32_t *sizes, uint32_t max_contours, double *xy, uint32_t max_points) { return flatten(get(m).Project(), sizes, max_contours, xy, max_points); }

/// 射线：返回交点数；每个交点 5 个数（三角形、距离、xyz）
uint32_t mf_ray_cast(const mf_manifold *m, const double *origin, const double *end, double *out, uint32_t max)
{
	auto hits = get(m).RayCast(vec3(origin[0], origin[1], origin[2]), vec3(end[0], end[1], end[2]));
	for (size_t i = 0; i < hits.size() && i < max; ++i)
	{
		out[5 * i] = double(hits[i].faceID);
		out[5 * i + 1] = hits[i].distance;
		out[5 * i + 2] = hits[i].position.x;
		out[5 * i + 3] = hits[i].position.y;
		out[5 * i + 4] = hits[i].position.z;
	}
	return uint32_t(hits.size());
}

int mf_status(const mf_manifold *m) { return int(get(m).Status()); }
uint32_t mf_num_vert(const mf_manifold *m) { return uint32_t(get(m).NumVert()); }
uint32_t mf_num_tri(const mf_manifold *m) { return uint32_t(get(m).NumTri()); }
int mf_genus(const mf_manifold *m) { return get(m).Genus(); }
double mf_volume(const mf_manifold *m) { return get(m).Volume(); }
double mf_surface_area(const mf_manifold *m) { return get(m).SurfaceArea(); }

/// 导出网格（只带位置）：verts 要 3·mf_num_vert 个、tris 要 3·mf_num_tri 个
void mf_get_mesh(const mf_manifold *m, double *verts, uint32_t *tris)
{
	MeshGL64 mesh = get(m).GetMeshGL64();
	for (size_t v = 0; v < mesh.NumVert(); ++v)
		for (int k = 0; k < 3; ++k)
			verts[3 * v + k] = mesh.vertProperties[mesh.numProp * v + k];
	for (size_t i = 0; i < mesh.triVerts.size(); ++i)
		tris[i] = uint32_t(mesh.triVerts[i]);
}

/// 多边形三角化（上游 Triangulate）：返回三角形数，写进 out（3 个下标一组，最多 max_tris 个）
uint32_t mf_triangulate(const double *xy, const uint32_t *contour_sizes, uint32_t num_contours, double epsilon, uint32_t *out, uint32_t max_tris)
{
	std::vector<ivec3> tris = Triangulate(polygons(xy, contour_sizes, num_contours), epsilon);
	for (size_t i = 0; i < tris.size() && i < max_tris; ++i)
		for (int k = 0; k < 3; ++k)
			out[3 * i + k] = uint32_t(tris[i][k]);
	return uint32_t(tris.size());
}

} // extern "C"
