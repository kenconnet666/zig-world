//! DetourCrowd：群体移动（走廊、局部边界、邻近格、寻路队列、速度避让），移植自 recastnavigation 9f4ce64 DetourCrowd（zlib），
//! 见 docs/design/physics/navigation.md。
const crowd = @import("crowd.zig");
const proximity_grid = @import("proximity_grid.zig");
const path_queue = @import("path_queue.zig");
const local_boundary = @import("local_boundary.zig");
const path_corridor = @import("path_corridor.zig");
const obstacle_avoidance = @import("obstacle_avoidance.zig");

pub const Crowd = crowd.Crowd;
pub const Agent = crowd.Agent;
pub const AgentParams = crowd.AgentParams;
pub const AgentState = crowd.AgentState;
pub const MoveRequestState = crowd.MoveRequestState;
pub const Neighbour = crowd.Neighbour;
pub const DebugInfo = crowd.DebugInfo;
pub const max_neighbours = crowd.max_neighbours;
pub const max_corners = crowd.max_corners;
pub const max_obstacle_avoidance_params = crowd.max_obstacle_avoidance_params;
pub const max_query_filter_type = crowd.max_query_filter_type;
pub const UpdateFlags = crowd.UpdateFlags;
pub const ProximityGrid = proximity_grid.ProximityGrid;
pub const PathQueue = path_queue.PathQueue;
pub const LocalBoundary = local_boundary.LocalBoundary;
pub const PathCorridor = path_corridor.PathCorridor;
pub const Corners = path_corridor.Corners;
pub const ObstacleAvoidanceQuery = obstacle_avoidance.ObstacleAvoidanceQuery;
pub const ObstacleAvoidanceParams = obstacle_avoidance.Params;
pub const ObstacleAvoidanceDebugData = obstacle_avoidance.DebugData;

test {
    _ = crowd;
    _ = proximity_grid;
    _ = path_queue;
    _ = local_boundary;
    _ = path_corridor;
    _ = obstacle_avoidance;
}
