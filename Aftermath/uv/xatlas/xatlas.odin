package xatlas

// Bindings for xatlas's C API (third_party/xatlas/source/xatlas/xatlas_c.h),
// linked statically from lib/xatlas.lib (Aftermath/build_deps.bat, .sh).
// xatlas (MIT) is OzoneUV's alternative chart search, flattener and packer;
// this copy has one opt-in patch (third_party/xatlas/OZONE_PATCH.md). The
// C names lose their "xatlas" prefix here: xatlasAtlas is xatlas.Atlas.

import "core:c"

when ODIN_OS == .Windows {
	foreign import xatlas_lib {"lib/xatlas.lib", "system:ucrt.lib", "system:msvcrt.lib", "system:vcruntime.lib", "system:msvcprt.lib"} // built with /MD (DLL C/C++ runtime)
} else when ODIN_OS == .Darwin {
	foreign import xatlas_lib {"lib/xatlas.a", "system:c++"} // built by build_deps.sh
} else {
	foreign import xatlas_lib {"lib/xatlas.a", "system:stdc++", "system:pthread"} // built by build_deps.sh
}

ChartType :: enum c.int {
	PLANAR,
	ORTHO,
	LSCM,
	PIECEWISE,
	INVALID,
}

Chart :: struct {
	faceArray:  [^]u32,
	atlasIndex: u32,
	faceCount:  u32,
	type:       ChartType,
	material:   u32,
}

Vertex :: struct {
	atlasIndex: i32,
	chartIndex: i32,
	uv:         [2]f32,
	xref:       u32,
}

Mesh :: struct {
	chartArray:  [^]Chart,
	indexArray:  [^]u32,
	vertexArray: [^]Vertex,
	chartCount:  u32,
	indexCount:  u32,
	vertexCount: u32,
}

Atlas :: struct {
	image:         [^]u32,
	meshes:        [^]Mesh,
	utilization:   [^]f32,
	width:         u32,
	height:        u32,
	atlasCount:    u32,
	chartCount:    u32,
	meshCount:     u32,
	texelsPerUnit: f32,
}

IndexFormat :: enum c.int {
	UINT16,
	UINT32,
}

MeshDecl :: struct {
	vertexPositionData:   rawptr,
	vertexNormalData:     rawptr,
	vertexUvData:         rawptr,
	indexData:            rawptr,
	faceIgnoreData:       [^]bool,
	faceMaterialData:     [^]u32,
	faceVertexCount:      [^]u8,
	vertexCount:          u32,
	vertexPositionStride: u32,
	vertexNormalStride:   u32,
	vertexUvStride:       u32,
	indexCount:           u32,
	indexOffset:          i32,
	faceCount:            u32,
	indexFormat:          IndexFormat,
	epsilon:              f32,
}

UvMeshDecl :: struct {
	vertexUvData:     rawptr,
	indexData:        rawptr,
	faceMaterialData: [^]u32,
	vertexCount:      u32,
	vertexStride:     u32,
	indexCount:       u32,
	indexOffset:      i32,
	indexFormat:      IndexFormat,
}

AddMeshError :: enum c.int {
	SUCCESS,
	ERROR,
	INDEXOUTOFRANGE,
	INVALIDFACEVERTEXCOUNT,
	INVALIDINDEXCOUNT,
}

ParameterizeFunc :: proc "c" (positions: [^]f32, texcoords: [^]f32, vertexCount: u32, indices: [^]u32, indexCount: u32)

ChartOptions :: struct {
	paramFunc:             ParameterizeFunc,
	maxChartArea:          f32,
	maxBoundaryLength:     f32,
	normalDeviationWeight: f32,
	roundnessWeight:       f32,
	straightnessWeight:    f32,
	normalSeamWeight:      f32,
	textureSeamWeight:     f32,
	maxCost:               f32,
	maxIterations:         u32,
	useInputMeshUvs:       bool,
	fixWinding:            bool,
	incrementalGrowing:    bool, // OzoneUV patch, see third_party/xatlas/OZONE_PATCH.md
}

PackOptions :: struct {
	maxChartSize:       u32,
	padding:            u32,
	texelsPerUnit:      f32,
	resolution:         u32,
	bilinear:           bool,
	blockAlign:         bool,
	bruteForce:         bool,
	createImage:        bool,
	rotateChartsToAxis: bool,
	rotateCharts:       bool,
}

ProgressCategory :: enum c.int {
	ADDMESH,
	COMPUTECHARTS,
	PACKCHARTS,
	BUILDOUTPUTMESHES,
}

ProgressFunc :: proc "c" (category: ProgressCategory, progress: c.int, userData: rawptr) -> bool

@(default_calling_convention = "c", link_prefix = "xatlas")
foreign xatlas_lib {
	Create :: proc() -> ^Atlas ---
	Destroy :: proc(atlas: ^Atlas) ---
	AddMesh :: proc(atlas: ^Atlas, meshDecl: ^MeshDecl, meshCountHint: u32) -> AddMeshError ---
	AddMeshJoin :: proc(atlas: ^Atlas) ---
	AddUvMesh :: proc(atlas: ^Atlas, decl: ^UvMeshDecl) -> AddMeshError ---
	UvMeshDeclInit :: proc(decl: ^UvMeshDecl) ---
	ComputeCharts :: proc(atlas: ^Atlas, chartOptions: ^ChartOptions) ---
	PackCharts :: proc(atlas: ^Atlas, packOptions: ^PackOptions) ---
	SetProgressCallback :: proc(atlas: ^Atlas, progressFunc: ProgressFunc, progressUserData: rawptr) ---
	AddMeshErrorString :: proc(error: AddMeshError) -> cstring ---
	MeshDeclInit :: proc(meshDecl: ^MeshDecl) ---
	ChartOptionsInit :: proc(chartOptions: ^ChartOptions) ---
	PackOptionsInit :: proc(packOptions: ^PackOptions) ---
}
