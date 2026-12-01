// 物理模块的 C 接口：Zig 只通过这个文件用 Jolt（docs/design/boundaries.md）。结构体的 Zig 镜像在 root.zig，
// 布局由测试对照 jw_sizeof 检查。
//
// 规矩：
// - 只用 C 类型和平铺的结构体；不抛异常（Jolt 关了异常编）。
// - 分配全部转给 Zig 传进来的钩子（包括这里自己建的对象），调试分配器能查到 Jolt 的泄漏。
// - 物体编号就是 Jolt 的 BodyID（下标 + 8 位代数），删了的编号查得出；所有接口都容忍过期编号。
// - 世界的接口只在拥有它的线程、两次 jw_world_step 之间调用（用不加锁的 BodyInterface）。
#include <Jolt/Jolt.h>

#include <Jolt/Core/Factory.h>
#include <Jolt/Core/Mutex.h>
#include <Jolt/Core/JobSystemThreadPool.h>
#include <Jolt/Core/TempAllocator.h>
#include <Jolt/Physics/Body/BodyCreationSettings.h>
#include <Jolt/Physics/Collision/BroadPhase/BroadPhaseLayerInterfaceTable.h>
#include <Jolt/Physics/Collision/BroadPhase/ObjectVsBroadPhaseLayerFilterTable.h>
#include <Jolt/Physics/Collision/ObjectLayerPairFilterTable.h>
#include <Jolt/Physics/Collision/Shape/BoxShape.h>
#include <Jolt/Physics/Collision/Shape/CapsuleShape.h>
#include <Jolt/Physics/Collision/Shape/CylinderShape.h>
#include <Jolt/Physics/Collision/Shape/SphereShape.h>
#include <Jolt/Physics/Collision/Shape/MeshShape.h>
#include <Jolt/Physics/Collision/RayCast.h>
#include <Jolt/Physics/Collision/CastResult.h>
#include <Jolt/Physics/Collision/ShapeCast.h>
#include <Jolt/Physics/Collision/CollideShape.h>
#include <Jolt/Physics/Collision/CollisionCollectorImpl.h>
#include <Jolt/Physics/Collision/NarrowPhaseQuery.h>
#include <Jolt/Core/QuickSort.h>
#include <Jolt/Physics/Character/CharacterVirtual.h>
#include <Jolt/Physics/Constraints/ConeConstraint.h>
#include <Jolt/Physics/Constraints/DistanceConstraint.h>
#include <Jolt/Physics/Constraints/SwingTwistConstraint.h>
#include <Jolt/Physics/Constraints/SixDOFConstraint.h>
#include <Jolt/Physics/Constraints/FixedConstraint.h>
#include <Jolt/Physics/Constraints/HingeConstraint.h>
#include <Jolt/Physics/Constraints/PointConstraint.h>
#include <Jolt/Physics/Constraints/SliderConstraint.h>
#include <Jolt/Physics/PhysicsSettings.h>
#include <Jolt/Physics/PhysicsSystem.h>
#include <Jolt/RegisterTypes.h>

#include <algorithm>
#include <cstdarg>
#include <cstdio>
#include <initializer_list>
#include <new>
#include <utility>

JPH_SUPPRESS_WARNINGS

using namespace JPH;

namespace {

// 这里自己建的对象也走 Jolt 的分配钩子
template <class T, class... Args> T *make(Args &&...args)
{
	void *p = AlignedAllocate(sizeof(T), alignof(T));
	return p != nullptr ? new (p) T(std::forward<Args>(args)...) : nullptr;
}

template <class T> void destroy(T *p)
{
	if (p == nullptr)
		return;
	p->~T();
	AlignedFree(p);
}

} // namespace

extern "C" {

// ---------------------------------------------------------------------------------------------
// 进程级：分配和日志钩子、类型登记、任务系统
// ---------------------------------------------------------------------------------------------

/// 分配和日志钩子。allocate 为空时用 Jolt 默认的分配（五个分配函数要么都给要么都不给）。
/// 钩子会从 Jolt 的工作线程调用，要线程安全。
typedef struct jw_hooks
{
	void *(*allocate)(size_t size);
	void *(*reallocate)(void *block, size_t old_size, size_t new_size);
	void (*free)(void *block);
	void *(*aligned_allocate)(size_t size, size_t alignment);
	void (*aligned_free)(void *block);
	/// level：0 = Jolt 的跟踪信息，1 = 断言失败（只有 -Djolt-debug 时有）；message 不以 0 结尾
	void (*log)(int level, const char *message, size_t len);
} jw_hooks;

static void (*g_log)(int, const char *, size_t) = nullptr;
static JobSystemThreadPool *g_jobs = nullptr;

static void log_message(int level, const char *buffer, int n, size_t capacity)
{
	if (g_log == nullptr || n < 0)
		return;
	g_log(level, buffer, size_t(n) < capacity ? size_t(n) : capacity - 1);
}

static void trace_impl(const char *fmt, ...)
{
	char buffer[1024];
	va_list list;
	va_start(list, fmt);
	int n = vsnprintf(buffer, sizeof(buffer), fmt, list);
	va_end(list);
	log_message(0, buffer, n, sizeof(buffer));
}

#ifdef JPH_ENABLE_ASSERTS
static bool assert_failed_impl(const char *expression, const char *message, const char *file, uint line)
{
	char buffer[1024];
	int n = snprintf(buffer, sizeof(buffer), "%s:%u: (%s) %s", file, line, expression, message != nullptr ? message : "");
	log_message(1, buffer, n, sizeof(buffer));
	return true; // 断在这里（调试器里停下，没有调试器就崩溃），不带着坏状态继续跑
}
#endif

/// 进程里只调一次（和 jw_shutdown 成对，之后可以再调）。worker_threads 是任务系统的工作线程数，调用线程也干活。
/// 编译开关和库不一致（双精度、CPU 特性……）时返回 false。
bool jw_init(const jw_hooks *hooks, uint32_t worker_threads)
{
	if (Factory::sInstance != nullptr)
		return false;
	if (hooks != nullptr && hooks->allocate != nullptr)
	{
		Allocate = hooks->allocate;
		Reallocate = hooks->reallocate;
		Free = hooks->free;
		AlignedAllocate = hooks->aligned_allocate;
		AlignedFree = hooks->aligned_free;
	}
	else
		RegisterDefaultAllocator();
	g_log = hooks != nullptr ? hooks->log : nullptr;
	Trace = trace_impl;
	JPH_IF_ENABLE_ASSERTS(AssertFailed = assert_failed_impl;)
	if (!VerifyJoltVersionID())
		return false;

	Factory::sInstance = make<Factory>();
	RegisterTypes();
	// 临时做法：先用 Jolt 自带的线程池。引擎的任务系统做好后换成接到同一个池上的 JobSystem（docs/design/performance.md）
	g_jobs = make<JobSystemThreadPool>(cMaxPhysicsJobs, cMaxPhysicsBarriers, int(worker_threads));
	return true;
}

void jw_shutdown(void)
{
	if (Factory::sInstance == nullptr)
		return;
	destroy(g_jobs);
	g_jobs = nullptr;
	UnregisterTypes();
	destroy(Factory::sInstance);
	Factory::sInstance = nullptr;
	g_log = nullptr;
}

// ---------------------------------------------------------------------------------------------
// 世界
// ---------------------------------------------------------------------------------------------

enum { JW_MAX_LAYERS = 32, JW_MAX_BROAD_PHASE_LAYERS = 8 };

typedef struct jw_world_desc
{
	uint32_t max_bodies;
	uint32_t max_body_pairs;
	uint32_t max_contact_constraints;
	uint32_t temp_allocator_bytes;		///< 每步的临时内存（预先分配一块）
	uint32_t layer_count;				///< 物体层数，1..32
	uint32_t broad_phase_layer_count;	///< 宽相层数（1..8），每层一棵树；至少把静止和运动的分开
	uint32_t collision_masks[JW_MAX_LAYERS];	///< collision_masks[a] 的第 b 位：层 a 和层 b 碰撞（两边任一边设了就算）
	uint8_t broad_phase_of_layer[JW_MAX_LAYERS];	///< 每个物体层归哪个宽相层
	float gravity[3];
} jw_world_desc;

/// 接触事件（kind：0 添加、1 持续、2 移除；移除时法线和深度是 0）
typedef struct jw_contact_event
{
	uint32_t kind;
	uint32_t body1, sub1, body2, sub2;
	float normal[3];
	float penetration_depth;
	uint32_t is_sensor;
} jw_contact_event;

/// 把接触回调记下来（对照移植版的 ContactEvents）
class RecordingContactListener final : public ContactListener
{
public:
	Array<jw_contact_event> events;
	Mutex mutex;

	void record(uint32_t kind, const Body &b1, const Body &b2, const ContactManifold &m, const ContactSettings &s)
	{
		jw_contact_event e = { kind, b1.GetID().GetIndexAndSequenceNumber(), m.mSubShapeID1.GetValue(), b2.GetID().GetIndexAndSequenceNumber(), m.mSubShapeID2.GetValue(),
			{ m.mWorldSpaceNormal.GetX(), m.mWorldSpaceNormal.GetY(), m.mWorldSpaceNormal.GetZ() }, m.mPenetrationDepth, s.mIsSensor ? 1u : 0u };
		lock_guard lock(mutex);
		events.push_back(e);
	}
	virtual void OnContactAdded(const Body &b1, const Body &b2, const ContactManifold &m, ContactSettings &s) override { record(0, b1, b2, m, s); }
	virtual void OnContactPersisted(const Body &b1, const Body &b2, const ContactManifold &m, ContactSettings &s) override { record(1, b1, b2, m, s); }
	virtual void OnContactRemoved(const SubShapeIDPair &p) override
	{
		jw_contact_event e = { 2, p.GetBody1ID().GetIndexAndSequenceNumber(), p.GetSubShapeID1().GetValue(), p.GetBody2ID().GetIndexAndSequenceNumber(), p.GetSubShapeID2().GetValue(), { 0, 0, 0 }, 0, 0 };
		lock_guard lock(mutex);
		events.push_back(e);
	}
};

struct jw_world
{
	ObjectLayerPairFilterTable layer_pairs;
	BroadPhaseLayerInterfaceTable broad_phase_layers;
	ObjectVsBroadPhaseLayerFilterTable *object_vs_broad_phase = nullptr;
	TempAllocatorImpl temp;
	PhysicsSystem system;
	RecordingContactListener *contacts = nullptr;

	explicit jw_world(const jw_world_desc &d) :
		layer_pairs(d.layer_count),
		broad_phase_layers(d.layer_count, d.broad_phase_layer_count),
		temp(d.temp_allocator_bytes)
	{
		for (uint32_t a = 0; a < d.layer_count; ++a)
		{
			broad_phase_layers.MapObjectToBroadPhaseLayer(ObjectLayer(a), BroadPhaseLayer(d.broad_phase_of_layer[a]));
			for (uint32_t b = 0; b < d.layer_count; ++b)
				if ((d.collision_masks[a] >> b) & 1u)
					layer_pairs.EnableCollision(ObjectLayer(a), ObjectLayer(b));
		}
		// 这张表在构造时从上面两张表算出来，所以要等它们配好再建
		object_vs_broad_phase = make<ObjectVsBroadPhaseLayerFilterTable>(broad_phase_layers, d.broad_phase_layer_count, layer_pairs, d.layer_count);
		system.Init(d.max_bodies, 0, d.max_body_pairs, d.max_contact_constraints, broad_phase_layers, *object_vs_broad_phase, layer_pairs);
		system.SetGravity(Vec3(d.gravity[0], d.gravity[1], d.gravity[2]));
	}

	~jw_world()
	{
		BodyIDVector ids;
		system.GetBodies(ids);
		BodyInterface &bi = system.GetBodyInterfaceNoLock();
		if (!ids.empty())
		{
			Array<BodyID> added;
			for (BodyID id : ids)
				if (bi.IsAdded(id))
					added.push_back(id);
			if (!added.empty())
				bi.RemoveBodies(added.data(), int(added.size()));
			bi.DestroyBodies(ids.data(), int(ids.size()));
		}
	}
};

/// 参数不合法、还没 jw_init 时返回空。
jw_world *jw_world_create(const jw_world_desc *desc)
{
	if (g_jobs == nullptr || desc == nullptr)
		return nullptr;
	if (desc->layer_count == 0 || desc->layer_count > JW_MAX_LAYERS || desc->broad_phase_layer_count == 0
		|| desc->broad_phase_layer_count > JW_MAX_BROAD_PHASE_LAYERS || desc->max_bodies == 0)
		return nullptr;
	for (uint32_t a = 0; a < desc->layer_count; ++a)
		if (desc->broad_phase_of_layer[a] >= desc->broad_phase_layer_count)
			return nullptr;
	return make<jw_world>(*desc);
}

/// 移除并销毁世界里剩下的所有物体。
void jw_world_destroy(jw_world *w)
{
	if (w == nullptr)
		return;
	ObjectVsBroadPhaseLayerFilterTable *table = w->object_vs_broad_phase;
	RecordingContactListener *contacts = w->contacts;
	destroy(w);
	destroy(contacts);
	destroy(table); // PhysicsSystem 引用着它，最后释放
}

void jw_world_set_gravity(jw_world *w, const float *gravity)
{
	w->system.SetGravity(Vec3(gravity[0], gravity[1], gravity[2]));
}

/// 建物体之后大量加了静态物体时调一次（重建宽相的树），不要每帧调。
void jw_world_optimize_broad_phase(jw_world *w)
{
	w->system.OptimizeBroadPhase();
}

static RVec3 rvec3(const double *v);

/// 世界查询的一个命中（射线：只有 body / sub_shape / fraction）
typedef struct jw_query_hit
{
	uint32_t body;
	uint32_t sub_shape;
	float fraction;
	float penetration_depth;
	float normal[3];		///< 接触法线（-normalize(penetration_axis)，指向查询的形状）
	float point[3];			///< 物体表面上的接触点（相对查询的基点）
} jw_query_hit;

static void fill_hit(const CollideShapeResult &r, jw_query_hit *out)
{
	out->body = r.mBodyID2.GetIndexAndSequenceNumber();
	out->sub_shape = r.mSubShapeID2.GetValue();
	out->penetration_depth = r.mPenetrationDepth;
	Vec3 n = -r.mPenetrationAxis.NormalizedOr(Vec3::sZero());
	out->normal[0] = n.GetX(); out->normal[1] = n.GetY(); out->normal[2] = n.GetZ();
	out->point[0] = r.mContactPointOn2.GetX(); out->point[1] = r.mContactPointOn2.GetY(); out->point[2] = r.mContactPointOn2.GetZ();
}

/// 最近的射线命中；没有时返回 0
uint32_t jw_world_cast_ray(const jw_world *w, const double *origin, const float *direction, jw_query_hit *out)
{
	RRayCast ray { rvec3(origin), Vec3(direction[0], direction[1], direction[2]) };
	RayCastResult hit;
	if (!w->system.GetNarrowPhaseQuery().CastRay(ray, hit))
		return 0;
	*out = {};
	out->body = hit.mBodyID.GetIndexAndSequenceNumber();
	out->sub_shape = hit.mSubShapeID2.GetValue();
	out->fraction = hit.mFraction;
	return 1;
}

/// 球从 start 扫 direction，最近的命中（接触点相对 start）；没有时返回 0
uint32_t jw_world_cast_sphere(const jw_world *w, float radius, const double *start, const float *direction, jw_query_hit *out)
{
	SphereShape sphere(radius);
	sphere.SetEmbedded();
	RVec3 s = rvec3(start);
	RShapeCast cast(&sphere, Vec3::sOne(), RMat44::sTranslation(s), Vec3(direction[0], direction[1], direction[2]));
	ShapeCastSettings settings;
	ClosestHitCollisionCollector<CastShapeCollector> c;
	w->system.GetNarrowPhaseQuery().CastShape(cast, settings, s, c);
	if (!c.HadHit())
		return 0;
	fill_hit(c.mHit, out);
	out->fraction = c.mHit.mFraction;
	return 1;
}

/// 球和世界碰撞：全部命中（接触点相对 center）按物体、子形状排好写进 out，返回总数（可能大于 max）
uint32_t jw_world_collide_sphere(const jw_world *w, float radius, const double *center, float max_separation, jw_query_hit *out, uint32_t max)
{
	SphereShape sphere(radius);
	sphere.SetEmbedded();
	RVec3 c0 = rvec3(center);
	CollideShapeSettings settings;
	settings.mMaxSeparationDistance = max_separation;
	AllHitCollisionCollector<CollideShapeCollector> c;
	w->system.GetNarrowPhaseQuery().CollideShape(&sphere, Vec3::sOne(), RMat44::sTranslation(c0), settings, c0, c);
	QuickSort(c.mHits.begin(), c.mHits.end(), [](const CollideShapeResult &a, const CollideShapeResult &b) {
		if (a.mBodyID2 != b.mBodyID2) return a.mBodyID2 < b.mBodyID2;
		return a.mSubShapeID2.GetValue() < b.mSubShapeID2.GetValue();
	});
	uint32_t n = uint32_t(c.mHits.size());
	for (uint32_t i = 0; i < n && i < max; ++i)
	{
		out[i] = {};
		fill_hit(c.mHits[i], &out[i]);
	}
	return n;
}

// ---------------------------------------------------------------------------------------------
// 虚拟角色
// ---------------------------------------------------------------------------------------------

/// 胶囊角色（形状偏移把底部放到原点）
typedef struct jw_character_desc
{
	float capsule_half_height;
	float capsule_radius;
	float shape_offset[3];
	float max_slope_angle;
	float mass;
	float max_strength;
	float character_padding;
	uint32_t layer;			///< 查询用的对象层（默认过滤器）
} jw_character_desc;

typedef struct jw_character_state
{
	double position[3];
	float linear_velocity[3];
	float ground_velocity[3];
	float ground_normal[3];
	uint32_t ground_state;		///< EGroundState
	uint32_t ground_body;
} jw_character_state;

struct jw_character
{
	Ref<CharacterVirtual> c;
	ObjectLayer layer;
};

jw_character *jw_character_create(jw_world *w, const jw_character_desc *d, const double *position)
{
	Ref<CharacterVirtualSettings> s = new CharacterVirtualSettings;
	s->mShape = new CapsuleShape(d->capsule_half_height, d->capsule_radius);
	s->mShapeOffset = Vec3(d->shape_offset[0], d->shape_offset[1], d->shape_offset[2]);
	s->mMaxSlopeAngle = d->max_slope_angle;
	s->mMass = d->mass;
	s->mMaxStrength = d->max_strength;
	s->mCharacterPadding = d->character_padding;
	jw_character *ch = make<jw_character>();
	ch->c = new CharacterVirtual(s, rvec3(position), Quat::sIdentity(), &w->system);
	ch->layer = ObjectLayer(d->layer);
	return ch;
}

void jw_character_destroy(jw_character *ch)
{
	destroy(ch);
}

void jw_character_set_linear_velocity(jw_character *ch, const float *v)
{
	ch->c->SetLinearVelocity(Vec3(v[0], v[1], v[2]));
}

/// ExtendedUpdate（默认设置：贴地 0.5、台阶 0.4）
void jw_character_extended_update(jw_character *ch, jw_world *w, float dt, const float *gravity)
{
	CharacterVirtual::ExtendedUpdateSettings settings;
	ch->c->ExtendedUpdate(dt, Vec3(gravity[0], gravity[1], gravity[2]), settings, w->system.GetDefaultBroadPhaseLayerFilter(ch->layer), w->system.GetDefaultLayerFilter(ch->layer), {}, {}, w->temp);
}

void jw_character_get_state(const jw_character *ch, jw_character_state *out)
{
	const CharacterVirtual &c = *ch->c;
	RVec3 p = c.GetPosition();
	out->position[0] = double(p.GetX()); out->position[1] = double(p.GetY()); out->position[2] = double(p.GetZ());
	Vec3 v = c.GetLinearVelocity(), gv = c.GetGroundVelocity(), gn = c.GetGroundNormal();
	v.StoreFloat3((Float3 *)out->linear_velocity);
	gv.StoreFloat3((Float3 *)out->ground_velocity);
	gn.StoreFloat3((Float3 *)out->ground_normal);
	out->ground_state = uint32_t(c.GetGroundState());
	out->ground_body = c.GetGroundBodyID().GetIndexAndSequenceNumber();
}

/// 开始记接触回调（之后用 jw_world_take_contact_events 取）
void jw_world_record_contacts(jw_world *w)
{
	if (w->contacts == nullptr)
		w->contacts = make<RecordingContactListener>();
	w->system.SetContactListener(w->contacts);
}

/// 取记下的接触事件（按回调的顺序），取完清空；返回总数（可能大于 max）
uint32_t jw_world_take_contact_events(jw_world *w, jw_contact_event *out, uint32_t max)
{
	if (w->contacts == nullptr)
		return 0;
	uint32_t n = uint32_t(w->contacts->events.size());
	for (uint32_t i = 0; i < n && i < max; ++i)
		out[i] = w->contacts->events[i];
	w->contacts->events.clear();
	return n;
}

/// 前进 dt 秒，分 collision_steps 个子步。返回 Jolt 的 EPhysicsUpdateError 位（0 表示正常）。
uint32_t jw_world_step(jw_world *w, float dt, uint32_t collision_steps)
{
	return uint32_t(w->system.Update(dt, int(collision_steps), &w->temp, g_jobs));
}

uint32_t jw_world_body_count(const jw_world *w)
{
	return w->system.GetNumBodies();
}

uint32_t jw_world_active_body_count(const jw_world *w)
{
	return w->system.GetNumActiveBodies(EBodyType::RigidBody);
}

// ---------------------------------------------------------------------------------------------
// 物体
// ---------------------------------------------------------------------------------------------

enum { JW_SHAPE_BOX = 0, JW_SHAPE_SPHERE = 1, JW_SHAPE_CAPSULE = 2, JW_SHAPE_CYLINDER = 3, JW_SHAPE_GRID_MESH = 4 };
enum { JW_MOTION_STATIC = 0, JW_MOTION_KINEMATIC = 1, JW_MOTION_DYNAMIC = 2 };

typedef struct jw_body_desc
{
	double position[3];
	float rotation[4];			///< xyzw
	float linear_velocity[3];
	float angular_velocity[3];
	/// 盒子：半边长；球：[0] 半径；胶囊、圆柱（沿本地 Y）：[0] 半高（不含球头）、[1] 半径
	float size[3];
	uint8_t shape;				///< JW_SHAPE_*
	uint8_t motion;				///< JW_MOTION_*
	uint16_t layer;
	float friction;
	float restitution;
	float mass;					///< > 0 时覆盖按形状和密度算出的质量（转动惯量按比例缩放）
	uint8_t motion_quality;		///< 0 离散、1 线性扫掠（连续碰撞检测）
	uint8_t is_sensor;			///< 传感器（只报接触，不产生碰撞响应）
	uint8_t enhanced_internal_edge_removal;
} jw_body_desc;

static const Shape *make_shape(const jw_body_desc &d)
{
	ShapeSettings::ShapeResult result;
	switch (d.shape)
	{
	case JW_SHAPE_BOX:
	{
		// 半边长太小时把凸半径缩小，否则 Jolt 报错
		float smallest = std::min(d.size[0], std::min(d.size[1], d.size[2]));
		result = BoxShapeSettings(Vec3(d.size[0], d.size[1], d.size[2]), std::min(cDefaultConvexRadius, smallest)).Create();
		break;
	}
	case JW_SHAPE_SPHERE:
		result = SphereShapeSettings(d.size[0]).Create();
		break;
	case JW_SHAPE_CAPSULE:
		result = CapsuleShapeSettings(d.size[0], d.size[1]).Create();
		break;
	case JW_SHAPE_CYLINDER:
		result = CylinderShapeSettings(d.size[0], d.size[1], std::min(cDefaultConvexRadius, std::min(d.size[0], d.size[1]))).Create();
		break;
	case JW_SHAPE_GRID_MESH:
	{
		// y = 0 的平面网格：半边长 size[0]，每边 size[1] 格，每格两个三角形（法线朝上；顺序和 compare.zig 一样）
		float h = d.size[0];
		uint32_t n = uint32_t(d.size[1]);
		VertexList vertices;
		for (uint32_t j = 0; j <= n; ++j)
			for (uint32_t i = 0; i <= n; ++i)
				vertices.push_back(Float3(-h + 2.0f * h * float(i) / float(n), 0.0f, -h + 2.0f * h * float(j) / float(n)));
		IndexedTriangleList triangles;
		for (uint32_t j = 0; j < n; ++j)
			for (uint32_t i = 0; i < n; ++i)
			{
				uint32_t a = j * (n + 1) + i, c = a + n + 1;
				triangles.push_back(IndexedTriangle(a, c, c + 1));
				triangles.push_back(IndexedTriangle(a, c + 1, a + 1));
			}
		result = MeshShapeSettings(vertices, triangles).Create();
		break;
	}
	default:
		return nullptr;
	}
	if (result.HasError())
	{
		Trace("jw: shape error: %s", result.GetError().c_str());
		return nullptr;
	}
	const Shape *shape = result.Get().GetPtr();
	shape->AddRef(); // 结果对象释放前先拿住，建完物体后放掉
	return shape;
}

/// 一次加入 count 个物体（Jolt 成批插进宽相），编号写进 out_ids；建不了的（形状不合法、层越界、物体数到了上限）
/// 写 0xffffffff。返回建成的个数。
uint32_t jw_world_add_bodies(jw_world *w, const jw_body_desc *descs, uint32_t count, uint32_t *out_ids)
{
	BodyInterface &bi = w->system.GetBodyInterfaceNoLock();
	Array<BodyID> moving, fixed;
	for (uint32_t i = 0; i < count; ++i)
	{
		const jw_body_desc &d = descs[i];
		out_ids[i] = BodyID::cInvalidBodyID;
		if (d.motion > JW_MOTION_DYNAMIC || d.layer >= w->layer_pairs.GetNumObjectLayers())
			continue;
		const Shape *shape = make_shape(d);
		if (shape == nullptr)
			continue;
		BodyCreationSettings s(shape, RVec3(Real(d.position[0]), Real(d.position[1]), Real(d.position[2])),
			Quat(d.rotation[0], d.rotation[1], d.rotation[2], d.rotation[3]).Normalized(), EMotionType(d.motion), ObjectLayer(d.layer));
		s.mLinearVelocity = Vec3(d.linear_velocity[0], d.linear_velocity[1], d.linear_velocity[2]);
		s.mAngularVelocity = Vec3(d.angular_velocity[0], d.angular_velocity[1], d.angular_velocity[2]);
		s.mFriction = d.friction;
		s.mRestitution = d.restitution;
		s.mMotionQuality = d.motion_quality != 0 ? EMotionQuality::LinearCast : EMotionQuality::Discrete;
		s.mIsSensor = d.is_sensor != 0;
		s.mEnhancedInternalEdgeRemoval = d.enhanced_internal_edge_removal != 0;
		if (d.mass > 0.0f)
		{
			s.mOverrideMassProperties = EOverrideMassProperties::CalculateInertia;
			s.mMassPropertiesOverride.mMass = d.mass;
		}
		Body *body = bi.CreateBody(s);
		shape->Release(); // 物体已经拿住形状（或者没建成，形状在这里释放）
		if (body == nullptr)
			continue;
		out_ids[i] = body->GetID().GetIndexAndSequenceNumber();
		(d.motion == JW_MOTION_STATIC ? fixed : moving).push_back(body->GetID());
	}
	for (Array<BodyID> *group : { &fixed, &moving })
	{
		if (group->empty())
			continue;
		BodyInterface::AddState state = bi.AddBodiesPrepare(group->data(), int(group->size()));
		bi.AddBodiesFinalize(group->data(), int(group->size()), state, group == &moving ? EActivation::Activate : EActivation::DontActivate);
	}
	return uint32_t(fixed.size() + moving.size());
}

/// 移除并销毁物体；过期的、无效的编号忽略。返回实际删掉的个数。
uint32_t jw_world_remove_bodies(jw_world *w, const uint32_t *ids, uint32_t count)
{
	BodyInterface &bi = w->system.GetBodyInterfaceNoLock();
	const BodyLockInterfaceNoLock &locks = w->system.GetBodyLockInterfaceNoLock();
	Array<BodyID> added, all;
	for (uint32_t i = 0; i < count; ++i)
	{
		BodyID id(ids[i]);
		if (id.IsInvalid() || locks.TryGetBody(id) == nullptr)
			continue;
		if (std::find(all.begin(), all.end(), id) != all.end())
			continue; // 同一个编号传了两次
		all.push_back(id);
		if (bi.IsAdded(id))
			added.push_back(id);
	}
	if (!added.empty())
		bi.RemoveBodies(added.data(), int(added.size()));
	if (!all.empty())
		bi.DestroyBodies(all.data(), int(all.size()));
	return uint32_t(all.size());
}

/// 读位姿：positions 每个物体 3 个 double，rotations 每个 4 个 float（xyzw）。过期的编号不写，对应的 valid 位是 0
///（valid 可以是空）。返回有效的个数。
uint32_t jw_world_get_poses(const jw_world *w, const uint32_t *ids, uint32_t count, double *positions, float *rotations, uint8_t *valid)
{
	const BodyLockInterfaceNoLock &locks = w->system.GetBodyLockInterfaceNoLock();
	uint32_t n = 0;
	for (uint32_t i = 0; i < count; ++i)
	{
		BodyID id(ids[i]);
		const Body *body = id.IsInvalid() ? nullptr : locks.TryGetBody(id);
		if (valid != nullptr)
			valid[i] = body != nullptr;
		if (body == nullptr)
			continue;
		RVec3 p = body->GetPosition();
		Quat q = body->GetRotation();
		positions[3 * i + 0] = double(p.GetX());
		positions[3 * i + 1] = double(p.GetY());
		positions[3 * i + 2] = double(p.GetZ());
		rotations[4 * i + 0] = q.GetX();
		rotations[4 * i + 1] = q.GetY();
		rotations[4 * i + 2] = q.GetZ();
		rotations[4 * i + 3] = q.GetW();
		++n;
	}
	return n;
}

/// 读速度：每个物体线速度、角速度各 3 个 float。过期的编号不写。返回有效的个数。
uint32_t jw_world_get_velocities(const jw_world *w, const uint32_t *ids, uint32_t count, float *linear, float *angular)
{
	const BodyLockInterfaceNoLock &locks = w->system.GetBodyLockInterfaceNoLock();
	uint32_t n = 0;
	for (uint32_t i = 0; i < count; ++i)
	{
		BodyID id(ids[i]);
		const Body *body = id.IsInvalid() ? nullptr : locks.TryGetBody(id);
		if (body == nullptr)
			continue;
		body->GetLinearVelocity().StoreFloat3(reinterpret_cast<Float3 *>(linear + 3 * i));
		body->GetAngularVelocity().StoreFloat3(reinterpret_cast<Float3 *>(angular + 3 * i));
		++n;
	}
	return n;
}

/// 活动物体的编号，按 Jolt 内部活动数组的顺序（对照唤醒 / 入睡的顺序）。写最多 capacity 个，返回总数。
uint32_t jw_world_get_active_bodies(const jw_world *w, uint32_t *out, uint32_t capacity)
{
	BodyIDVector ids;
	w->system.GetActiveBodies(EBodyType::RigidBody, ids);
	for (size_t i = 0; i < ids.size() && i < capacity; ++i)
		out[i] = ids[i].GetIndexAndSequenceNumber();
	return uint32_t(ids.size());
}

/// 设线速度并唤醒；过期的编号、静态物体忽略。
void jw_world_set_linear_velocities(jw_world *w, const uint32_t *ids, uint32_t count, const float *velocities)
{
	BodyInterface &bi = w->system.GetBodyInterfaceNoLock();
	const BodyLockInterfaceNoLock &locks = w->system.GetBodyLockInterfaceNoLock();
	for (uint32_t i = 0; i < count; ++i)
	{
		BodyID id(ids[i]);
		const Body *body = id.IsInvalid() ? nullptr : locks.TryGetBody(id);
		if (body == nullptr || body->IsStatic())
			continue;
		bi.SetLinearVelocity(id, Vec3(velocities[3 * i + 0], velocities[3 * i + 1], velocities[3 * i + 2]));
		bi.ActivateBody(id);
	}
}

// ---------------------------------------------------------------------------------------------
// 约束
// ---------------------------------------------------------------------------------------------

enum { JW_CONSTRAINT_FIXED = 0, JW_CONSTRAINT_POINT = 1, JW_CONSTRAINT_DISTANCE = 2, JW_CONSTRAINT_HINGE = 3, JW_CONSTRAINT_SLIDER = 4, JW_CONSTRAINT_CONE = 5, JW_CONSTRAINT_SWING_TWIST = 6, JW_CONSTRAINT_SIX_DOF = 7 };

typedef struct jw_spring
{
	float frequency_or_stiffness;
	float damping;
	uint8_t mode;				///< ESpringMode
	uint8_t pad[3];
} jw_spring;

/// 平铺的约束设置（各类型只用自己的字段）
typedef struct jw_constraint_desc
{
	double point1[3];
	double point2[3];
	/// 固定：两个物体的参考系 x、y 轴
	float axis_x1[3];
	float axis_y1[3];
	float axis_x2[3];
	float axis_y2[3];
	/// 距离：最小 / 最大距离；铰链：转角限位；滑动：位移限位
	float limit_min;
	float limit_max;
	jw_spring limits_spring;
	/// 铰链：摩擦力矩；滑动：摩擦力
	float max_friction;
	jw_spring motor_spring;
	float motor_min_force, motor_max_force, motor_min_torque, motor_max_torque;
	/// 建好后设的马达状态和目标（铰链：角速度 / 转角；滑动：速度 / 位移）
	float target_velocity;
	float target_position;
	uint8_t motor_state;		///< EMotorState（摆动-扭转：摆动马达）
	uint8_t twist_motor_state;	///< 摆动-扭转的扭转马达（设置和摆动马达一样）
	uint8_t swing_type;			///< ESwingType
	uint8_t pad2;
	/// 锥：half_cone_angle；摆动-扭转：法线 / 平面半锥角、扭转限位
	float half_cone_angle;
	float plane_half_cone_angle;
	float twist_min;
	float twist_max;
	/// 摆动-扭转马达的目标：约束空间的角速度和朝向（xyzw）
	float target_angular_velocity[3];
	float target_orientation[4];
	/// 六自由度：每个轴的限位、摩擦、马达状态，平移马达的目标（转动目标用上面两个；限位弹簧、马达设置所有轴共用）
	float dof_limit_min[6];
	float dof_limit_max[6];
	float dof_max_friction[6];
	float dof_target_velocity[3];
	float dof_target_position[3];
	uint8_t dof_motor_state[6];
	uint8_t pad3[2];
	uint32_t type;				///< JW_CONSTRAINT_*
	uint32_t priority;
	uint8_t world_space;		///< 1 = EConstraintSpace::WorldSpace
	uint8_t auto_detect_point;
	uint8_t num_velocity_steps;
	uint8_t num_position_steps;
} jw_constraint_desc;

static Vec3 vec3(const float *v) { return Vec3(v[0], v[1], v[2]); }
static RVec3 rvec3(const double *v) { return RVec3(Real(v[0]), Real(v[1]), Real(v[2])); }
static SpringSettings spring(const jw_spring &s) { return SpringSettings(ESpringMode(s.mode), s.frequency_or_stiffness, s.damping); }
static MotorSettings motor(const jw_constraint_desc &d)
{
	MotorSettings m;
	m.mSpringSettings = spring(d.motor_spring);
	m.SetForceLimits(d.motor_min_force, d.motor_max_force);
	m.SetTorqueLimits(d.motor_min_torque, d.motor_max_torque);
	return m;
}

/// 加一个约束：body1 是 0xffffffff 时固定到世界。返回约束在世界里的序号，建不了时返回 0xffffffff。
uint32_t jw_world_add_constraint(jw_world *w, const jw_constraint_desc *d, uint32_t body1, uint32_t body2)
{
	const BodyLockInterfaceNoLock &locks = w->system.GetBodyLockInterfaceNoLock();
	Body *b1 = BodyID(body1).IsInvalid() ? &Body::sFixedToWorld : locks.TryGetBody(BodyID(body1));
	Body *b2 = locks.TryGetBody(BodyID(body2));
	if (b1 == nullptr || b2 == nullptr)
		return 0xffffffff;
	EConstraintSpace space = d->world_space ? EConstraintSpace::WorldSpace : EConstraintSpace::LocalToBodyCOM;
	TwoBodyConstraint *c = nullptr;
	auto common = [&](ConstraintSettings &s) {
		s.mConstraintPriority = d->priority;
		s.mNumVelocityStepsOverride = d->num_velocity_steps;
		s.mNumPositionStepsOverride = d->num_position_steps;
	};
	switch (d->type)
	{
	case JW_CONSTRAINT_FIXED:
	{
		FixedConstraintSettings s;
		common(s);
		s.mSpace = space;
		s.mAutoDetectPoint = d->auto_detect_point != 0;
		s.mPoint1 = rvec3(d->point1);
		s.mAxisX1 = vec3(d->axis_x1);
		s.mAxisY1 = vec3(d->axis_y1);
		s.mPoint2 = rvec3(d->point2);
		s.mAxisX2 = vec3(d->axis_x2);
		s.mAxisY2 = vec3(d->axis_y2);
		c = s.Create(*b1, *b2);
		break;
	}
	case JW_CONSTRAINT_POINT:
	{
		PointConstraintSettings s;
		common(s);
		s.mSpace = space;
		s.mPoint1 = rvec3(d->point1);
		s.mPoint2 = rvec3(d->point2);
		c = s.Create(*b1, *b2);
		break;
	}
	case JW_CONSTRAINT_DISTANCE:
	{
		DistanceConstraintSettings s;
		common(s);
		s.mSpace = space;
		s.mPoint1 = rvec3(d->point1);
		s.mPoint2 = rvec3(d->point2);
		s.mMinDistance = d->limit_min;
		s.mMaxDistance = d->limit_max;
		s.mLimitsSpringSettings = spring(d->limits_spring);
		c = s.Create(*b1, *b2);
		break;
	}
	case JW_CONSTRAINT_HINGE:
	{
		// 铰链轴在 axis_x、法线轴在 axis_y
		HingeConstraintSettings s;
		common(s);
		s.mSpace = space;
		s.mPoint1 = rvec3(d->point1);
		s.mHingeAxis1 = vec3(d->axis_x1);
		s.mNormalAxis1 = vec3(d->axis_y1);
		s.mPoint2 = rvec3(d->point2);
		s.mHingeAxis2 = vec3(d->axis_x2);
		s.mNormalAxis2 = vec3(d->axis_y2);
		s.mLimitsMin = d->limit_min;
		s.mLimitsMax = d->limit_max;
		s.mLimitsSpringSettings = spring(d->limits_spring);
		s.mMaxFrictionTorque = d->max_friction;
		s.mMotorSettings = motor(*d);
		HingeConstraint *h = static_cast<HingeConstraint *>(s.Create(*b1, *b2));
		h->SetMotorState(EMotorState(d->motor_state));
		h->SetTargetAngularVelocity(d->target_velocity);
		h->SetTargetAngle(d->target_position);
		c = h;
		break;
	}
	case JW_CONSTRAINT_SLIDER:
	{
		// 滑动轴在 axis_x、法线轴在 axis_y
		SliderConstraintSettings s;
		common(s);
		s.mSpace = space;
		s.mAutoDetectPoint = d->auto_detect_point != 0;
		s.mPoint1 = rvec3(d->point1);
		s.mSliderAxis1 = vec3(d->axis_x1);
		s.mNormalAxis1 = vec3(d->axis_y1);
		s.mPoint2 = rvec3(d->point2);
		s.mSliderAxis2 = vec3(d->axis_x2);
		s.mNormalAxis2 = vec3(d->axis_y2);
		s.mLimitsMin = d->limit_min;
		s.mLimitsMax = d->limit_max;
		s.mLimitsSpringSettings = spring(d->limits_spring);
		s.mMaxFrictionForce = d->max_friction;
		s.mMotorSettings = motor(*d);
		SliderConstraint *sl = static_cast<SliderConstraint *>(s.Create(*b1, *b2));
		sl->SetMotorState(EMotorState(d->motor_state));
		sl->SetTargetVelocity(d->target_velocity);
		sl->SetTargetPosition(d->target_position);
		c = sl;
		break;
	}
	case JW_CONSTRAINT_CONE:
	{
		// 扭转轴在 axis_x
		ConeConstraintSettings s;
		common(s);
		s.mSpace = space;
		s.mPoint1 = rvec3(d->point1);
		s.mTwistAxis1 = vec3(d->axis_x1);
		s.mPoint2 = rvec3(d->point2);
		s.mTwistAxis2 = vec3(d->axis_x2);
		s.mHalfConeAngle = d->half_cone_angle;
		c = s.Create(*b1, *b2);
		break;
	}
	case JW_CONSTRAINT_SWING_TWIST:
	{
		// 扭转轴在 axis_x、平面轴在 axis_y
		SwingTwistConstraintSettings s;
		common(s);
		s.mSpace = space;
		s.mPosition1 = rvec3(d->point1);
		s.mTwistAxis1 = vec3(d->axis_x1);
		s.mPlaneAxis1 = vec3(d->axis_y1);
		s.mPosition2 = rvec3(d->point2);
		s.mTwistAxis2 = vec3(d->axis_x2);
		s.mPlaneAxis2 = vec3(d->axis_y2);
		s.mSwingType = ESwingType(d->swing_type);
		s.mNormalHalfConeAngle = d->half_cone_angle;
		s.mPlaneHalfConeAngle = d->plane_half_cone_angle;
		s.mTwistMinAngle = d->twist_min;
		s.mTwistMaxAngle = d->twist_max;
		s.mMaxFrictionTorque = d->max_friction;
		s.mSwingMotorSettings = motor(*d);
		s.mTwistMotorSettings = motor(*d);
		SwingTwistConstraint *st = static_cast<SwingTwistConstraint *>(s.Create(*b1, *b2));
		st->SetSwingMotorState(EMotorState(d->motor_state));
		st->SetTwistMotorState(EMotorState(d->twist_motor_state));
		st->SetTargetAngularVelocityCS(vec3(d->target_angular_velocity));
		st->SetTargetOrientationCS(Quat(d->target_orientation[0], d->target_orientation[1], d->target_orientation[2], d->target_orientation[3]));
		c = st;
		break;
	}
	case JW_CONSTRAINT_SIX_DOF:
	{
		SixDOFConstraintSettings s;
		common(s);
		s.mSpace = space;
		s.mPosition1 = rvec3(d->point1);
		s.mAxisX1 = vec3(d->axis_x1);
		s.mAxisY1 = vec3(d->axis_y1);
		s.mPosition2 = rvec3(d->point2);
		s.mAxisX2 = vec3(d->axis_x2);
		s.mAxisY2 = vec3(d->axis_y2);
		s.mSwingType = ESwingType(d->swing_type);
		for (int i = 0; i < 6; ++i)
		{
			s.mLimitMin[i] = d->dof_limit_min[i];
			s.mLimitMax[i] = d->dof_limit_max[i];
			s.mMaxFriction[i] = d->dof_max_friction[i];
			s.mMotorSettings[i] = motor(*d);
		}
		for (int i = 0; i < 3; ++i)
			s.mLimitsSpringSettings[i] = spring(d->limits_spring);
		SixDOFConstraint *sd = static_cast<SixDOFConstraint *>(s.Create(*b1, *b2));
		for (int i = 0; i < 6; ++i)
			sd->SetMotorState(SixDOFConstraint::EAxis(i), EMotorState(d->dof_motor_state[i]));
		sd->SetTargetVelocityCS(vec3(d->dof_target_velocity));
		sd->SetTargetPositionCS(vec3(d->dof_target_position));
		sd->SetTargetAngularVelocityCS(vec3(d->target_angular_velocity));
		sd->SetTargetOrientationCS(Quat(d->target_orientation[0], d->target_orientation[1], d->target_orientation[2], d->target_orientation[3]));
		c = sd;
		break;
	}
	default:
		return 0xffffffff;
	}
	w->system.AddConstraint(c);
	return w->system.GetConstraints().size() - 1;
}

// ---------------------------------------------------------------------------------------------
// 布局检查：Zig 一侧的测试对照这些大小
// ---------------------------------------------------------------------------------------------

enum { JW_TYPE_HOOKS = 0, JW_TYPE_WORLD_DESC = 1, JW_TYPE_BODY_DESC = 2, JW_TYPE_CONSTRAINT_DESC = 3 };

size_t jw_sizeof(uint32_t type)
{
	switch (type)
	{
	case JW_TYPE_HOOKS: return sizeof(jw_hooks);
	case JW_TYPE_WORLD_DESC: return sizeof(jw_world_desc);
	case JW_TYPE_BODY_DESC: return sizeof(jw_body_desc);
	case JW_TYPE_CONSTRAINT_DESC: return sizeof(jw_constraint_desc);
	default: return 0;
	}
}

/// 库是不是双精度编的（Zig 一侧和构建选项对照）。
bool jw_double_precision(void)
{
#ifdef JPH_DOUBLE_PRECISION
	return true;
#else
	return false;
#endif
}

} // extern "C"
