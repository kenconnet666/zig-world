// C++ 版 Recast（third_party/recastnavigation）的 C 包装：跑和 Sample_SoloMesh / Sample_TileMesh 一样的流程，
// 保留每一步的结果给 Zig 版对照（compare.zig）。移植完成后和对照层一起删。
#include <string.h>
#include "Recast.h"

extern "C" {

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

rco_result* rco_build(const float* verts, int nverts, const int* tris, int ntris, const rco_config* cfg) {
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

int rco_nlayers(const rco_result* r) { return r->lset->nlayers; }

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

} // extern "C"
