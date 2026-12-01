// C++ 版 recastnavigation（third_party/recastnavigation）的 C 包装，给 Zig 版对照（recast.zig、detour.zig）：
// - rco_*：跑和 Sample_SoloMesh / Sample_TileMesh 一样的 Recast 流程，保留每一步的结果；
// - rcd_*：Detour 的建瓦片数据、导航网格和查询（默认过滤器，随机数是和 Zig 侧同一个 LCG）。
// 移植完成后和对照层一起删。
#include <stdlib.h>
#include <string.h>
#include "Recast.h"
#include "DetourNavMesh.h"
#include "DetourNavMeshBuilder.h"
#include "DetourNavMeshQuery.h"
#include "DetourCrowd.h"
#include "DetourObstacleAvoidance.h"
#include "DetourCommon.h"
#include "DetourTileCache.h"
#include "DetourTileCacheBuilder.h"
#include "fastlz.h"

extern "C" {

// 对照层专用：qsort 换成稳定的插入排序。上游建 BV 树、合并轮廓的洞时用不稳定的 qsort，相同键的顺序和 C 库有关；
// Zig 版用稳定排序（自己定的），这里让 C++ 版也稳定，结果才能逐位比。链接时这个定义盖过 C 库的（MinGW 的 qsort 不是 dllimport）。
void qsort(void* base, size_t num, size_t size, int (*cmp)(const void*, const void*)) {
    unsigned char* a = (unsigned char*)base;
    unsigned char* tmp = (unsigned char*)malloc(size);
    for (size_t i = 1; i < num; ++i) {
        memcpy(tmp, a + i * size, size);
        size_t j = i;
        while (j > 0 && cmp(a + (j - 1) * size, tmp) > 0) {
            memcpy(a + j * size, a + (j - 1) * size, size);
            --j;
        }
        memcpy(a + j * size, tmp, size);
    }
    free(tmp);
}

struct rco_config {
    float bmin[3], bmax[3];
    int width, height, border_size;
    float cs, ch, walkable_slope_angle;
    int walkable_height, walkable_climb, walkable_radius;
    int max_edge_len;
    float max_simplification_error;
    int min_region_area, merge_region_area, max_verts_per_poly;
    float detail_sample_dist, detail_sample_max_error;
    int partition; // 0 分水岭，1 单调，2 分层
    int median_filter;
};

struct rco_result {
    rcHeightfield* hf;
    rcCompactHeightfield* chf;
    rcContourSet* cset;
    rcPolyMesh* pmesh;
    rcPolyMeshDetail* dmesh;
    rcHeightfieldLayerSet* lset;
    int stage; // 做到哪一步（6 是全部做完）
};

void rco_free(rco_result* r) {
    rcFreeHeightField(r->hf);
    rcFreeCompactHeightfield(r->chf);
    rcFreeContourSet(r->cset);
    rcFreePolyMesh(r->pmesh);
    rcFreePolyMeshDetail(r->dmesh);
    rcFreeHeightfieldLayerSet(r->lset);
    delete r;
}

// with_layers 为 0 时不建高度场分层（和 Zig 的 pipeline.buildTile 一样的步骤，基准用）
static rco_result* build(const float* verts, int nverts, const int* tris, int ntris, const rco_config* cfg, int with_layers);
rco_result* rco_build(const float* verts, int nverts, const int* tris, int ntris, const rco_config* cfg) { return build(verts, nverts, tris, ntris, cfg, 1); }

static rco_result* build(const float* verts, int nverts, const int* tris, int ntris, const rco_config* cfg, int with_layers) {
    rcContext ctx(false);
    rco_result* r = new rco_result();
    memset(r, 0, sizeof(*r));
    r->hf = rcAllocHeightfield();
    if (!rcCreateHeightfield(&ctx, *r->hf, cfg->width, cfg->height, cfg->bmin, cfg->bmax, cfg->cs, cfg->ch)) return r;
    unsigned char* areas = new unsigned char[ntris];
    memset(areas, 0, ntris);
    rcMarkWalkableTriangles(&ctx, cfg->walkable_slope_angle, verts, nverts, tris, ntris, areas);
    bool ok = rcRasterizeTriangles(&ctx, verts, nverts, tris, areas, ntris, *r->hf, cfg->walkable_climb);
    delete[] areas;
    if (!ok) return r;
    rcFilterLowHangingWalkableObstacles(&ctx, cfg->walkable_climb, *r->hf);
    rcFilterLedgeSpans(&ctx, cfg->walkable_height, cfg->walkable_climb, *r->hf);
    rcFilterWalkableLowHeightSpans(&ctx, cfg->walkable_height, *r->hf);
    r->stage = 1;

    r->chf = rcAllocCompactHeightfield();
    if (!rcBuildCompactHeightfield(&ctx, cfg->walkable_height, cfg->walkable_climb, *r->hf, *r->chf)) return r;
    if (!rcErodeWalkableArea(&ctx, cfg->walkable_radius, *r->chf)) return r;
    if (cfg->median_filter && !rcMedianFilterWalkableArea(&ctx, *r->chf)) return r;
    if (cfg->partition == 0) {
        if (!rcBuildDistanceField(&ctx, *r->chf)) return r;
        if (!rcBuildRegions(&ctx, *r->chf, cfg->border_size, cfg->min_region_area, cfg->merge_region_area)) return r;
    } else if (cfg->partition == 1) {
        if (!rcBuildRegionsMonotone(&ctx, *r->chf, cfg->border_size, cfg->min_region_area, cfg->merge_region_area)) return r;
    } else {
        if (!rcBuildLayerRegions(&ctx, *r->chf, cfg->border_size, cfg->min_region_area)) return r;
    }
    r->stage = 2;

    r->cset = rcAllocContourSet();
    if (!rcBuildContours(&ctx, *r->chf, cfg->max_simplification_error, cfg->max_edge_len, *r->cset, RC_CONTOUR_TESS_WALL_EDGES)) return r;
    r->stage = 3;
    r->pmesh = rcAllocPolyMesh();
    if (!rcBuildPolyMesh(&ctx, *r->cset, cfg->max_verts_per_poly, *r->pmesh)) return r;
    r->stage = 4;
    r->dmesh = rcAllocPolyMeshDetail();
    if (!rcBuildPolyMeshDetail(&ctx, *r->pmesh, *r->chf, cfg->detail_sample_dist, cfg->detail_sample_max_error, *r->dmesh)) return r;
    r->stage = 5;
    if (!with_layers) return r;
    r->lset = rcAllocHeightfieldLayerSet();
    if (!rcBuildHeightfieldLayers(&ctx, *r->chf, cfg->border_size, cfg->walkable_height, *r->lset)) return r;
    r->stage = 6;
    return r;
}

int rco_stage(const rco_result* r) { return r->stage; }

// 实心高度场：按列（x 先、z 后）和链表顺序写出 smin、smax、area；out 为空时只数
int rco_hf_spans(const rco_result* r, unsigned int* out) {
    const rcHeightfield& hf = *r->hf;
    int n = 0;
    for (int i = 0; i < hf.width * hf.height; ++i) {
        for (const rcSpan* s = hf.spans[i]; s; s = s->next) {
            if (out) {
                out[n * 4 + 0] = (unsigned int)i;
                out[n * 4 + 1] = s->smin;
                out[n * 4 + 2] = s->smax;
                out[n * 4 + 3] = s->area;
            }
            ++n;
        }
    }
    return n;
}

struct rco_chf_view {
    int width, height, span_count, border_size, max_distance, max_regions;
    const unsigned char* areas;
    const unsigned short* dist;
};

void rco_chf(const rco_result* r, rco_chf_view* v) {
    const rcCompactHeightfield& c = *r->chf;
    v->width = c.width;
    v->height = c.height;
    v->span_count = c.spanCount;
    v->border_size = c.borderSize;
    v->max_distance = c.maxDistance;
    v->max_regions = c.maxRegions;
    v->areas = c.areas;
    v->dist = c.dist;
}

// 格：index、count；区间：y、reg、con、h
void rco_chf_cells(const rco_result* r, unsigned int* index, unsigned char* count) {
    const rcCompactHeightfield& c = *r->chf;
    for (int i = 0; i < c.width * c.height; ++i) {
        index[i] = c.cells[i].index;
        count[i] = (unsigned char)c.cells[i].count;
    }
}

void rco_chf_spans(const rco_result* r, unsigned short* y, unsigned short* reg, unsigned int* con, unsigned char* h) {
    const rcCompactHeightfield& c = *r->chf;
    for (int i = 0; i < c.spanCount; ++i) {
        y[i] = c.spans[i].y;
        reg[i] = c.spans[i].reg;
        con[i] = c.spans[i].con;
        h[i] = (unsigned char)c.spans[i].h;
    }
}

int rco_ncontours(const rco_result* r) { return r->cset->nconts; }

struct rco_contour_view {
    const int* verts;
    int nverts;
    const int* rverts;
    int nrverts;
    int reg, area;
};

void rco_contour(const rco_result* r, int i, rco_contour_view* v) {
    const rcContour& c = r->cset->conts[i];
    v->verts = c.verts;
    v->nverts = c.nverts;
    v->rverts = c.rverts;
    v->nrverts = c.nrverts;
    v->reg = c.reg;
    v->area = c.area;
}

struct rco_pmesh_view {
    const unsigned short* verts;
    const unsigned short* polys;
    const unsigned short* regs;
    const unsigned short* flags;
    const unsigned char* areas;
    int nverts, npolys, maxpolys, nvp;
};

void rco_pmesh(const rco_result* r, rco_pmesh_view* v) {
    const rcPolyMesh& m = *r->pmesh;
    v->verts = m.verts;
    v->polys = m.polys;
    v->regs = m.regs;
    v->flags = m.flags;
    v->areas = m.areas;
    v->nverts = m.nverts;
    v->npolys = m.npolys;
    v->maxpolys = m.maxpolys;
    v->nvp = m.nvp;
}

struct rco_dmesh_view {
    const unsigned int* meshes;
    const float* verts;
    const unsigned char* tris;
    int nmeshes, nverts, ntris;
};

void rco_dmesh(const rco_result* r, rco_dmesh_view* v) {
    const rcPolyMeshDetail& d = *r->dmesh;
    v->meshes = d.meshes;
    v->verts = d.verts;
    v->tris = d.tris;
    v->nmeshes = d.nmeshes;
    v->nverts = d.nverts;
    v->ntris = d.ntris;
}

int rco_nlayers(const rco_result* r) { return r->lset ? r->lset->nlayers : 0; }

struct rco_layer_view {
    float bmin[3], bmax[3];
    int width, height, minx, maxx, miny, maxy, hmin, hmax;
    const unsigned char* heights;
    const unsigned char* areas;
    const unsigned char* cons;
};

void rco_layer(const rco_result* r, int i, rco_layer_view* v) {
    const rcHeightfieldLayer& l = r->lset->layers[i];
    memcpy(v->bmin, l.bmin, sizeof(v->bmin));
    memcpy(v->bmax, l.bmax, sizeof(v->bmax));
    v->width = l.width;
    v->height = l.height;
    v->minx = l.minx;
    v->maxx = l.maxx;
    v->miny = l.miny;
    v->maxy = l.maxy;
    v->hmin = l.hmin;
    v->hmax = l.hmax;
    v->heights = l.heights;
    v->areas = l.areas;
    v->cons = l.cons;
}

// ─── Detour ───

struct rcd_tile_params {
    int tile_x, tile_y;
    float walkable_height, walkable_radius, walkable_climb;
    const float* off_verts;
    const float* off_rad;
    const unsigned short* off_flags;
    const unsigned char* off_areas;
    const unsigned char* off_dir;
    const unsigned int* off_user_id;
    int off_count;
};

// 用 rco_build 的多边形网格和细节网格建瓦片数据（多边形标志都是 1）；返回 0 是失败
int rcd_create_tile(const rco_result* r, const rcd_tile_params* p, unsigned char** data, int* size) {
    const rcPolyMesh& pm = *r->pmesh;
    const rcPolyMeshDetail& dm = *r->dmesh;
    unsigned short* flags = new unsigned short[pm.npolys];
    for (int i = 0; i < pm.npolys; ++i) flags[i] = 1;
    dtNavMeshCreateParams params;
    memset(&params, 0, sizeof(params));
    params.verts = pm.verts;
    params.vertCount = pm.nverts;
    params.polys = pm.polys;
    params.polyAreas = pm.areas;
    params.polyFlags = flags;
    params.polyCount = pm.npolys;
    params.nvp = pm.nvp;
    params.detailMeshes = dm.meshes;
    params.detailVerts = dm.verts;
    params.detailVertsCount = dm.nverts;
    params.detailTris = dm.tris;
    params.detailTriCount = dm.ntris;
    params.offMeshConVerts = p->off_verts;
    params.offMeshConRad = p->off_rad;
    params.offMeshConFlags = p->off_flags;
    params.offMeshConAreas = p->off_areas;
    params.offMeshConDir = p->off_dir;
    params.offMeshConUserID = p->off_user_id;
    params.offMeshConCount = p->off_count;
    params.walkableHeight = p->walkable_height;
    params.walkableRadius = p->walkable_radius;
    params.walkableClimb = p->walkable_climb;
    params.tileX = p->tile_x;
    params.tileY = p->tile_y;
    params.tileLayer = 0;
    memcpy(params.bmin, pm.bmin, sizeof(params.bmin));
    memcpy(params.bmax, pm.bmax, sizeof(params.bmax));
    params.cs = pm.cs;
    params.ch = pm.ch;
    params.buildBvTree = true;
    const bool ok = dtCreateNavMeshData(&params, data, size);
    delete[] flags;
    return ok;
}

// 从三角形建一个瓦片的数据（不建分层；基准里和 Zig 的 pipeline.buildTile 比）；返回 0 是没有多边形或失败
int rcd_tile_from_tris(const float* verts, int nverts, const int* tris, int ntris, const rco_config* cfg, const rcd_tile_params* p, unsigned char** data, int* size) {
    rco_result* r = build(verts, nverts, tris, ntris, cfg, 0);
    int ok = r->stage >= 5 && r->pmesh->npolys > 0 ? rcd_create_tile(r, p, data, size) : 0;
    rco_free(r);
    return ok;
}

void rcd_free_data(unsigned char* data) { dtFree(data); }

dtNavMesh* rcd_navmesh_new(const float* orig, float tile_width, float tile_height, int max_tiles, int max_polys) {
    dtNavMeshParams p;
    memcpy(p.orig, orig, sizeof(p.orig));
    p.tileWidth = tile_width;
    p.tileHeight = tile_height;
    p.maxTiles = max_tiles;
    p.maxPolys = max_polys;
    dtNavMesh* nav = dtAllocNavMesh();
    if (dtStatusFailed(nav->init(&p))) {
        dtFreeNavMesh(nav);
        return 0;
    }
    return nav;
}

void rcd_navmesh_free(dtNavMesh* nav) { dtFreeNavMesh(nav); }

// 加瓦片（数据归网格）；返回瓦片编号，0 是失败
unsigned int rcd_add_tile(dtNavMesh* nav, unsigned char* data, int size) {
    dtTileRef ref = 0;
    if (dtStatusFailed(nav->addTile(data, size, DT_TILE_FREE_DATA, 0, &ref))) return 0;
    return ref;
}

unsigned int rcd_remove_tile(dtNavMesh* nav, unsigned int ref) { return nav->removeTile(ref, 0, 0); }

const unsigned char* rcd_tile_data(const dtNavMesh* nav, int i, int* size) {
    const dtMeshTile* t = nav->getTile(i);
    if (!t || !t->header) return 0;
    *size = t->dataSize;
    return t->data;
}

unsigned int rcd_tile_ref_at(const dtNavMesh* nav, int x, int y) { return nav->getTileRefAt(x, y, 0); }

static unsigned int g_rand = 1;
static float frand() {
    g_rand = g_rand * 1664525u + 1013904223u;
    return (float)(g_rand >> 8) / 16777216.0f;
}
void rcd_seed(unsigned int s) { g_rand = s; }

static const dtQueryFilter g_filter;

dtNavMeshQuery* rcd_query_new(const dtNavMesh* nav, int max_nodes) {
    dtNavMeshQuery* q = dtAllocNavMeshQuery();
    if (dtStatusFailed(q->init(nav, max_nodes))) {
        dtFreeNavMeshQuery(q);
        return 0;
    }
    return q;
}
void rcd_query_free(dtNavMeshQuery* q) { dtFreeNavMeshQuery(q); }

unsigned int rcd_random(dtNavMeshQuery* q, unsigned int* ref, float* pt) { return q->findRandomPoint(&g_filter, frand, ref, pt); }
unsigned int rcd_random_circle(dtNavMeshQuery* q, unsigned int start, const float* c, float r, unsigned int* ref, float* pt) {
    return q->findRandomPointAroundCircle(start, c, r, &g_filter, frand, ref, pt);
}
unsigned int rcd_nearest(dtNavMeshQuery* q, const float* c, const float* ext, unsigned int* ref, float* pt, int* over) {
    bool o = false;
    unsigned int s = q->findNearestPoly(c, ext, &g_filter, ref, pt, &o);
    *over = o ? 1 : 0;
    return s;
}
unsigned int rcd_query_polys(dtNavMeshQuery* q, const float* c, const float* ext, unsigned int* polys, int* count, int max) {
    return q->queryPolygons(c, ext, &g_filter, polys, count, max);
}
unsigned int rcd_closest(dtNavMeshQuery* q, unsigned int ref, const float* pos, float* out, int* over) {
    bool o = false;
    unsigned int s = q->closestPointOnPoly(ref, pos, out, &o);
    *over = o ? 1 : 0;
    return s;
}
unsigned int rcd_boundary(dtNavMeshQuery* q, unsigned int ref, const float* pos, float* out) { return q->closestPointOnPolyBoundary(ref, pos, out); }
unsigned int rcd_height(dtNavMeshQuery* q, unsigned int ref, const float* pos, float* h) { return q->getPolyHeight(ref, pos, h); }
unsigned int rcd_find_path(dtNavMeshQuery* q, unsigned int s, unsigned int e, const float* sp, const float* ep, unsigned int* path, int* count, int max) {
    return q->findPath(s, e, sp, ep, &g_filter, path, count, max);
}
unsigned int rcd_straight(dtNavMeshQuery* q, const float* sp, const float* ep, const unsigned int* path, int n, float* pts, unsigned char* flags, unsigned int* refs, int* count, int max, int options) {
    return q->findStraightPath(sp, ep, path, n, pts, flags, refs, count, max, options);
}
unsigned int rcd_raycast(dtNavMeshQuery* q, unsigned int ref, const float* s, const float* e, unsigned int options, unsigned int* path, int max_path, unsigned int prev,
                         float* t, float* normal, int* edge, int* count, float* cost) {
    dtRaycastHit hit;
    memset(&hit, 0, sizeof(hit));
    hit.path = path;
    hit.maxPath = max_path;
    unsigned int st = q->raycast(ref, s, e, &g_filter, options, &hit, prev);
    *t = hit.t;
    memcpy(normal, hit.hitNormal, sizeof(hit.hitNormal));
    *edge = hit.hitEdgeIndex;
    *count = hit.pathCount;
    *cost = hit.pathCost;
    return st;
}
unsigned int rcd_move(dtNavMeshQuery* q, unsigned int ref, const float* s, const float* e, float* result, unsigned int* visited, int* count, int max) {
    return q->moveAlongSurface(ref, s, e, &g_filter, result, visited, count, max);
}
unsigned int rcd_around_circle(dtNavMeshQuery* q, unsigned int ref, const float* c, float r, unsigned int* refs, unsigned int* parents, float* costs, int* count, int max) {
    return q->findPolysAroundCircle(ref, c, r, &g_filter, refs, parents, costs, count, max);
}
unsigned int rcd_around_shape(dtNavMeshQuery* q, unsigned int ref, const float* verts, int nverts, unsigned int* refs, unsigned int* parents, float* costs, int* count, int max) {
    return q->findPolysAroundShape(ref, verts, nverts, &g_filter, refs, parents, costs, count, max);
}
unsigned int rcd_dijkstra_path(dtNavMeshQuery* q, unsigned int end, unsigned int* path, int* count, int max) { return q->getPathFromDijkstraSearch(end, path, count, max); }
unsigned int rcd_local(dtNavMeshQuery* q, unsigned int ref, const float* c, float r, unsigned int* refs, unsigned int* parents, int* count, int max) {
    return q->findLocalNeighbourhood(ref, c, r, &g_filter, refs, parents, count, max);
}
unsigned int rcd_wall_dist(dtNavMeshQuery* q, unsigned int ref, const float* c, float r, float* dist, float* pos, float* normal) {
    return q->findDistanceToWall(ref, c, r, &g_filter, dist, pos, normal);
}
unsigned int rcd_wall_segs(dtNavMeshQuery* q, unsigned int ref, float* segs, unsigned int* refs, int* count, int max) {
    return q->getPolyWallSegments(ref, &g_filter, segs, refs, count, max);
}
// 分片找路从开始到结束（每次 iters 步），返回 finalize 的状态；updates 是 update 的次数
unsigned int rcd_sliced(dtNavMeshQuery* q, unsigned int s, unsigned int e, const float* sp, const float* ep, unsigned int options, int iters, unsigned int* path, int* count, int max, int* updates) {
    unsigned int st = q->initSlicedFindPath(s, e, sp, ep, &g_filter, options);
    *updates = 0;
    while (dtStatusInProgress(st)) {
        st = q->updateSlicedFindPath(iters, 0);
        ++*updates;
    }
    if (dtStatusFailed(st)) {
        *count = 0;
        return st;
    }
    return q->finalizeSlicedFindPath(path, count, max);
}

// ─── DetourCrowd ───

dtObstacleAvoidanceQuery* rcd_oa_new(int max_circles, int max_segments) {
    dtObstacleAvoidanceQuery* q = dtAllocObstacleAvoidanceQuery();
    if (!q->init(max_circles, max_segments)) {
        dtFreeObstacleAvoidanceQuery(q);
        return 0;
    }
    return q;
}
void rcd_oa_free(dtObstacleAvoidanceQuery* q) { dtFreeObstacleAvoidanceQuery(q); }
void rcd_oa_reset(dtObstacleAvoidanceQuery* q) { q->reset(); }
void rcd_oa_add_circle(dtObstacleAvoidanceQuery* q, const float* pos, float rad, const float* vel, const float* dvel) { q->addCircle(pos, rad, vel, dvel); }
void rcd_oa_add_segment(dtObstacleAvoidanceQuery* q, const float* p, const float* r) { q->addSegment(p, r); }
// adaptive 为 0 时网格采样；返回采样数
int rcd_oa_sample(dtObstacleAvoidanceQuery* q, int adaptive, const float* pos, float rad, float vmax, const float* vel, const float* dvel, float* nvel, const dtObstacleAvoidanceParams* params) {
    return adaptive ? q->sampleVelocityAdaptive(pos, rad, vmax, vel, dvel, nvel, params) : q->sampleVelocityGrid(pos, rad, vmax, vel, dvel, nvel, params);
}

dtCrowd* rcd_crowd_new(int max_agents, float max_agent_radius, dtNavMesh* nav) {
    dtCrowd* c = dtAllocCrowd();
    if (!c->init(max_agents, max_agent_radius, nav)) {
        dtFreeCrowd(c);
        return 0;
    }
    return c;
}
void rcd_crowd_free(dtCrowd* c) { dtFreeCrowd(c); }
void rcd_crowd_set_oa_params(dtCrowd* c, int idx, const dtObstacleAvoidanceParams* p) { c->setObstacleAvoidanceParams(idx, p); }
int rcd_crowd_add(dtCrowd* c, const float* pos, const dtCrowdAgentParams* p) { return c->addAgent(pos, p); }
void rcd_crowd_remove(dtCrowd* c, int idx) { c->removeAgent(idx); }
int rcd_crowd_request_target(dtCrowd* c, int idx, unsigned int ref, const float* pos) { return c->requestMoveTarget(idx, ref, pos); }
int rcd_crowd_request_velocity(dtCrowd* c, int idx, const float* vel) { return c->requestMoveVelocity(idx, vel); }
int rcd_crowd_reset_target(dtCrowd* c, int idx) { return c->resetMoveTarget(idx); }
void rcd_crowd_update(dtCrowd* c, float dt) { c->update(dt, 0); }
int rcd_crowd_sample_count(const dtCrowd* c) { return c->getVelocitySampleCount(); }

// 一个角色的状态（对照用的全部字段）
struct rcd_agent_view {
    int active, state, partial, target_state, npath, ncorners, nneis, nsegs;
    float npos[3], vel[3], dvel[3], nvel[3], desired_speed, topology_opt_time, target_replan_time;
    float corridor_pos[3], corridor_target[3], target_pos[3];
    unsigned int target_ref;
    float corner_verts[DT_CROWDAGENT_MAX_CORNERS * 3];
    unsigned char corner_flags[DT_CROWDAGENT_MAX_CORNERS];
    unsigned int corner_polys[DT_CROWDAGENT_MAX_CORNERS];
    int nei_idx[DT_CROWDAGENT_MAX_NEIGHBOURS];
    float nei_dist[DT_CROWDAGENT_MAX_NEIGHBOURS];
    float segs[8 * 6];
    float boundary_center[3];
    const unsigned int* path;
};
void rcd_crowd_agent(dtCrowd* c, int idx, rcd_agent_view* out) {
    const dtCrowdAgent* a = c->getAgent(idx);
    out->active = a->active;
    out->state = a->state;
    out->partial = a->partial;
    out->target_state = a->targetState;
    out->npath = a->corridor.getPathCount();
    out->path = a->corridor.getPath();
    out->ncorners = a->ncorners;
    out->nneis = a->nneis;
    out->nsegs = a->boundary.getSegmentCount();
    dtVcopy(out->npos, a->npos);
    dtVcopy(out->vel, a->vel);
    dtVcopy(out->dvel, a->dvel);
    dtVcopy(out->nvel, a->nvel);
    out->desired_speed = a->desiredSpeed;
    out->topology_opt_time = a->topologyOptTime;
    out->target_replan_time = a->targetReplanTime;
    dtVcopy(out->corridor_pos, a->corridor.getPos());
    dtVcopy(out->corridor_target, a->corridor.getTarget());
    dtVcopy(out->target_pos, a->targetPos);
    out->target_ref = a->targetRef;
    memcpy(out->corner_verts, a->cornerVerts, sizeof(out->corner_verts));
    memcpy(out->corner_flags, a->cornerFlags, sizeof(out->corner_flags));
    memcpy(out->corner_polys, a->cornerPolys, sizeof(out->corner_polys));
    for (int i = 0; i < a->nneis; ++i) {
        out->nei_idx[i] = a->neis[i].idx;
        out->nei_dist[i] = a->neis[i].dist;
    }
    for (int i = 0; i < out->nsegs; ++i) memcpy(&out->segs[i * 6], a->boundary.getSegment(i), sizeof(float) * 6);
    dtVcopy(out->boundary_center, a->boundary.getCenter());
}

} // extern "C"

// ─── DetourTileCache（压缩器和建瓦片的回调和 RecastDemo 的 Sample_TempObstacles 一样，标志只分可走 / 不可走） ───

namespace {
struct FastLZCompressor : dtTileCacheCompressor {
    int maxCompressedSize(const int bufferSize) override { return (int)(bufferSize * 1.05f) + 66; }
    dtStatus compress(const unsigned char* buffer, const int bufferSize, unsigned char* compressed, const int, int* compressedSize) override {
        *compressedSize = fastlz_compress(buffer, bufferSize, compressed);
        return DT_SUCCESS;
    }
    dtStatus decompress(const unsigned char* compressed, const int compressedSize, unsigned char* buffer, const int maxBufferSize, int* bufferSize) override {
        *bufferSize = fastlz_decompress(compressed, compressedSize, buffer, maxBufferSize);
        return *bufferSize < 0 ? DT_FAILURE : DT_SUCCESS;
    }
};
struct WalkFlags : dtTileCacheMeshProcess {
    void process(dtNavMeshCreateParams* params, unsigned char* polyAreas, unsigned short* polyFlags) override {
        for (int i = 0; i < params->polyCount; ++i) polyFlags[i] = polyAreas[i] == DT_TILECACHE_WALKABLE_AREA ? 1 : 0;
    }
};
FastLZCompressor g_comp;
WalkFlags g_proc;
dtTileCacheAlloc g_talloc;
} // namespace

extern "C" {

int rcd_fastlz_compress(const unsigned char* in, int n, unsigned char* out) { return fastlz_compress(in, n, out); }
unsigned int rcd_tc_build_layer(const dtTileCacheLayerHeader* h, const unsigned char* heights, const unsigned char* areas, const unsigned char* cons, unsigned char** data, int* size) {
    // 直接用传进来的头（它的填充字节是 0；拷一份不保证填充的内容）
    return dtBuildTileCacheLayer(&g_comp, const_cast<dtTileCacheLayerHeader*>(h), heights, areas, cons, data, size);
}
dtTileCache* rcd_tc_new(const dtTileCacheParams* p) {
    dtTileCache* tc = dtAllocTileCache();
    if (dtStatusFailed(tc->init(p, &g_talloc, &g_comp, &g_proc))) {
        dtFreeTileCache(tc);
        return 0;
    }
    return tc;
}
void rcd_tc_free(dtTileCache* tc) { dtFreeTileCache(tc); }
// 数据归缓存；失败时返回 0（数据还归调用方）
unsigned int rcd_tc_add_tile(dtTileCache* tc, unsigned char* data, int size) {
    dtCompressedTileRef ref = 0;
    if (dtStatusFailed(tc->addTile(data, size, DT_COMPRESSEDTILE_FREE_DATA, &ref))) return 0;
    return ref;
}
unsigned int rcd_tc_build_at(dtTileCache* tc, int tx, int ty, dtNavMesh* nav) { return tc->buildNavMeshTilesAt(tx, ty, nav); }
unsigned int rcd_tc_add_cylinder(dtTileCache* tc, const float* pos, float r, float h, unsigned int* ref) { return tc->addObstacle(pos, r, h, ref); }
unsigned int rcd_tc_add_box(dtTileCache* tc, const float* bmin, const float* bmax, unsigned int* ref) { return tc->addBoxObstacle(bmin, bmax, ref); }
unsigned int rcd_tc_add_obox(dtTileCache* tc, const float* center, const float* half, float yrad, unsigned int* ref) { return tc->addBoxObstacle(center, half, yrad, ref); }
unsigned int rcd_tc_remove_obstacle(dtTileCache* tc, unsigned int ref) { return tc->removeObstacle(ref); }
unsigned int rcd_tc_update(dtTileCache* tc, dtNavMesh* nav, int* up_to_date) {
    bool up = false;
    const unsigned int st = tc->update(0, nav, &up);
    *up_to_date = up;
    return st;
}

} // extern "C"
