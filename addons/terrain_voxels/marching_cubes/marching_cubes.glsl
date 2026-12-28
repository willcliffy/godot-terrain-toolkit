#[compute]
#version 450

// Marches one chunk. One invocation per voxel.
// Input: padded density grid of (n + 3)^3 samples (grid index = voxel corner + 1).
// Output: non-indexed triangles, 9 floats of position and 9 of normal per triangle.

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;

layout(set = 0, binding = 0, std430) restrict readonly buffer Density { float d[]; } density;
layout(set = 0, binding = 1, std430) restrict readonly buffer Lookup { int t[]; } lookup;
layout(set = 0, binding = 2, std430) restrict writeonly buffer Positions { float v[]; } positions;
layout(set = 0, binding = 3, std430) restrict writeonly buffer Normals { float v[]; } normals;
layout(set = 0, binding = 4, std430) restrict buffer Counter { uint count; } counter;

layout(push_constant, std430) uniform Params {
	float iso;
	float voxel_size;
	uint n;
	uint max_triangles;
} p;

const int edge_a[12] = int[12](0, 1, 2, 3, 4, 5, 6, 7, 0, 1, 2, 3);
const int edge_b[12] = int[12](1, 2, 3, 0, 5, 6, 7, 4, 4, 5, 6, 7);

const ivec3 corner_offsets[8] = ivec3[8](
	ivec3(0, 0, 0), ivec3(1, 0, 0), ivec3(1, 0, 1), ivec3(0, 0, 1),
	ivec3(0, 1, 0), ivec3(1, 1, 0), ivec3(1, 1, 1), ivec3(0, 1, 1)
);

const int offsets[256] = int[256](0,0,3,6,12,15,21,27,36,39,45,51,60,66,75,84,90,93,99,105,114,120,129,138,150,156,165,174,186,195,207,219,228,231,237,243,252,258,267,276,288,294,303,312,324,333,345,357,366,372,381,390,396,405,417,429,438,447,459,471,480,492,507,522,528,531,537,543,552,558,567,576,588,594,603,612,624,633,645,657,666,672,681,690,702,711,723,735,750,759,771,783,798,810,825,840,852,858,867,876,888,897,909,915,924,933,945,957,972,984,999,1008,1014,1023,1035,1047,1056,1068,1083,1092,1098,1110,1125,1140,1152,1167,1173,1185,1188,1191,1197,1203,1212,1218,1227,1236,1248,1254,1263,1272,1284,1293,1305,1317,1326,1332,1341,1350,1362,1371,1383,1395,1410,1419,1425,1437,1446,1458,1467,1482,1488,1494,1503,1512,1524,1533,1545,1557,1572,1581,1593,1605,1620,1632,1647,1662,1674,1683,1695,1707,1716,1728,1743,1758,1770,1782,1791,1806,1812,1827,1839,1845,1848,1854,1863,1872,1884,1893,1905,1917,1932,1941,1953,1965,1980,1986,1995,2004,2010,2019,2031,2043,2058,2070,2085,2100,2106,2118,2127,2142,2154,2163,2169,2181,2184,2193,2205,2217,2232,2244,2259,2268,2280,2292,2307,2322,2328,2337,2349,2355,2358,2364,2373,2382,2388,2397,2409,2415,2418,2427,2433,2445,2448,2454,2457,2460);
const int lengths[256] = int[256](0,3,3,6,3,6,6,9,3,6,6,9,6,9,9,6,3,6,6,9,6,9,9,12,6,9,9,12,9,12,12,9,3,6,6,9,6,9,9,12,6,9,9,12,9,12,12,9,6,9,9,6,9,12,12,9,9,12,12,9,12,15,15,6,3,6,6,9,6,9,9,12,6,9,9,12,9,12,12,9,6,9,9,12,9,12,12,15,9,12,12,15,12,15,15,12,6,9,9,12,9,12,6,9,9,12,12,15,12,15,9,6,9,12,12,9,12,15,9,6,12,15,15,12,15,6,12,3,3,6,6,9,6,9,9,12,6,9,9,12,9,12,12,9,6,9,9,12,9,12,12,15,9,6,12,9,12,9,15,6,6,9,9,12,9,12,12,15,9,12,12,15,12,15,15,12,9,12,12,9,12,15,15,12,12,9,15,6,15,12,6,3,6,9,9,12,9,12,12,15,9,12,12,15,6,9,9,6,9,12,12,15,12,15,15,6,12,9,15,12,9,6,12,3,9,12,12,15,12,15,9,12,12,15,15,6,9,12,6,3,6,9,9,6,9,12,6,3,9,6,12,3,6,3,3,0);

int grid_dim;

float sample_density(ivec3 g) {
	return density.d[g.x + grid_dim * (g.y + grid_dim * g.z)];
}

// Points toward increasing density (into the solid).
vec3 gradient(ivec3 g) {
	return vec3(
		sample_density(g + ivec3(1, 0, 0)) - sample_density(g - ivec3(1, 0, 0)),
		sample_density(g + ivec3(0, 1, 0)) - sample_density(g - ivec3(0, 1, 0)),
		sample_density(g + ivec3(0, 0, 1)) - sample_density(g - ivec3(0, 0, 1)));
}

void main() {
	ivec3 id = ivec3(gl_GlobalInvocationID);
	if (any(greaterThanEqual(id, ivec3(int(p.n))))) {
		return;
	}
	grid_dim = int(p.n) + 3;

	ivec3 g[8];
	float v[8];
	uint cube = 0u;
	for (int k = 0; k < 8; k++) {
		g[k] = id + corner_offsets[k] + ivec3(1);
		v[k] = sample_density(g[k]);
		if (v[k] < p.iso) {
			cube |= 1u << k;
		}
	}
	if (cube == 0u || cube == 255u) {
		return;
	}

	int start = offsets[cube];
	int count = lengths[cube];
	uint tri_count = uint(count / 3);
	uint base_tri = atomicAdd(counter.count, tri_count);
	if (base_tri >= p.max_triangles) {
		return; // Overflow is detected on the CPU by comparing the counter.
	}
	vec3 grad_cache[8];
	uint grad_ready = 0u;
	uint tri = base_tri;
	for (int i = 0; i < count; i += 3) {
		if (tri >= p.max_triangles) {
			return;
		}
		for (int j = 0; j < 3; j++) {
			int edge = lookup.t[start + i + j];
			int a = edge_a[edge];
			int b = edge_b[edge];
			float t = (p.iso - v[a]) / (v[b] - v[a]);

			vec3 pos = mix(vec3(id + corner_offsets[a]), vec3(id + corner_offsets[b]), t) * p.voxel_size;
			uint bit_a = 1u << uint(a);
			if ((grad_ready & bit_a) == 0u) {
				grad_cache[a] = gradient(g[a]);
				grad_ready |= bit_a;
			}
			uint bit_b = 1u << uint(b);
			if ((grad_ready & bit_b) == 0u) {
				grad_cache[b] = gradient(g[b]);
				grad_ready |= bit_b;
			}
			vec3 grad = mix(grad_cache[a], grad_cache[b], t);
			vec3 nrm = length(grad) > 1e-8 ? -normalize(grad) : vec3(0.0, 1.0, 0.0);

			uint o = (tri * 3u + uint(j)) * 3u;
			positions.v[o + 0u] = pos.x;
			positions.v[o + 1u] = pos.y;
			positions.v[o + 2u] = pos.z;
			normals.v[o + 0u] = nrm.x;
			normals.v[o + 1u] = nrm.y;
			normals.v[o + 2u] = nrm.z;
		}
		tri += 1u;
	}
}
