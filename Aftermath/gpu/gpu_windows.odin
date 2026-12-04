#+build windows
package gpu

// The GPU, where it gives exactly the CPU's answer: Direct3D 11 compute
// (built into Windows 10 and later; no extra install).
//
// Only exact work goes to the GPU, so a result never depends on the machine:
// with or without a GPU, every bit is the same.
//   - Rasterising chart masks for the packer (raster.odin): integer edge
//     tests, bits set with atomic OR (the same in any order).
// Floating-point work (flattening, ray casting) stays on the CPU: a GPU
// rounds differently, and those numbers steer the seams.
//
// The device is made on first use. Before it is trusted, a test set of
// triangles is rasterised on both; on any difference (or any error) the GPU
// is not used. A program can switch it off with `disabled`.

import "core:fmt"
import "core:sync"
import "core:time"
import "base:runtime"
import d3d11 "vendor:directx/d3d11"
import d3dcommon "vendor:directx/d3d_common"
import win32 "core:sys/windows"
import dxgi "vendor:directx/dxgi"

RASTER_MIN :: 2048 // charts with fewer small triangles are rasterised on the CPU (the round trip costs more)

@(private = "file")
Gpu :: struct {
	once:    sync.Once,
	mutex:   sync.Mutex,
	ok:      bool,
	name:    string, // the adapter, for the trace
	why_not: string, // why it is not used
	dev:     ^d3d11.IDevice,
	ctx:     ^d3d11.IDeviceContext,
	raster:  ^d3d11.IComputeShader,
	cbuf:    ^d3d11.IBuffer,
	// Growing buffers (capacity in elements) and their views.
	verts:     ^d3d11.IBuffer, verts_srv: ^d3d11.IShaderResourceView, verts_cap: int,
	tris:      ^d3d11.IBuffer, tris_srv:  ^d3d11.IShaderResourceView, tris_cap:  int,
	bits:      ^d3d11.IBuffer, bits_uav:  ^d3d11.IUnorderedAccessView, bits_cap: int,
	staging:   ^d3d11.IBuffer, staging_cap: int,
	calls:     int, // rasterisations done on the GPU (trace)
}

@(private = "file")
state: Gpu

// One thread per triangle; each covers its own bounding box (at most
// RASTER_GPU_SPAN texels across). Coordinates are taken relative to the box,
// so every product fits in 32 bits: |n| and |c - p| <= 65 * 256, two products
// and the reach stay below 2^31. The test is the CPU's (raster_tri), term for
// term, so the bits are the same.
@(private = "file")
RASTER_HLSL :: `
StructuredBuffer<int2> V : register(t0);
StructuredBuffer<int3> T : register(t1);
RWStructuredBuffer<uint> B : register(u0);
cbuffer C : register(b0) { uint n; int w; int h; uint words32; };

[numthreads(64, 1, 1)]
void main(uint3 id : SV_DispatchThreadID) {
	if (id.x >= n) return;
	int3 t = T[id.x];
	int2 p0 = V[t.x], p1 = V[t.y], p2 = V[t.z];
	int bx0 = clamp(min(p0.x, min(p1.x, p2.x)) >> 8, 0, w - 1);
	int bx1 = clamp(max(p0.x, max(p1.x, p2.x)) >> 8, 0, w - 1);
	int by0 = clamp(min(p0.y, min(p1.y, p2.y)) >> 8, 0, h - 1);
	int by1 = clamp(max(p0.y, max(p1.y, p2.y)) >> 8, 0, h - 1);
	int2 o = int2(bx0 * 256, by0 * 256);
	int2 q0 = p0 - o, q1 = p1 - o, q2 = p2 - o;
	if ((q1.x - q0.x) * (q2.y - q0.y) - (q1.y - q0.y) * (q2.x - q0.x) < 0) { int2 s = q1; q1 = q2; q2 = s; }
	int2 q[3] = { q0, q1, q2 };
	int2 nn[3];
	int reach[3];
	[unroll] for (int k = 0; k < 3; k++) {
		int2 e = q[(k + 1) % 3] - q[k];
		nn[k] = int2(-e.y, e.x);
		reach[k] = 128 * (abs(nn[k].x) + abs(nn[k].y));
	}
	for (int j = by0; j <= by1; j++) {
		int cy = (j - by0) * 256 + 128;
		for (int i = bx0; i <= bx1; i++) {
			int cx = (i - bx0) * 256 + 128;
			bool inside = true;
			[unroll] for (int k = 0; k < 3; k++) {
				if (nn[k].x * (cx - q[k].x) + nn[k].y * (cy - q[k].y) + reach[k] < 0) inside = false;
			}
			if (inside) InterlockedOr(B[j * words32 + (i >> 5)], 1u << (i & 31));
		}
	}
}
`

@(private = "file")
release :: proc(p: ^^$T) {
	if p^ != nil { p^->Release(); p^ = nil }
}

@(private = "file")
device_init :: proc() {
	if disabled != "" { state.why_not = disabled; return }
	levels := [1]d3d11.FEATURE_LEVEL{._11_0}
	if d3d11.CreateDevice(nil, .HARDWARE, nil, {}, &levels[0], 1, d3d11.SDK_VERSION, &state.dev, nil, &state.ctx) < 0 {
		state.why_not = "no Direct3D 11 GPU"
		return
	}
	// The adapter's name.
	{
		dd: ^dxgi.IDevice
		if state.dev->QueryInterface(dxgi.IDevice_UUID, (^rawptr)(&dd)) >= 0 {
			ad: ^dxgi.IAdapter
			if dd->GetAdapter(&ad) >= 0 {
				desc: dxgi.ADAPTER_DESC
				if ad->GetDesc(&desc) >= 0 {
					n := 0
					for n < len(desc.Description) && desc.Description[n] != 0 do n += 1
					buf := make([]u8, 4 * n, runtime.heap_allocator())
					m := 0
					for c in desc.Description[:n] { if c < 0x80 { buf[m] = u8(c); m += 1 } else { buf[m] = '?'; m += 1 } }
					state.name = string(buf[:m])
				}
				ad->Release()
			}
			dd->Release()
		}
	}
	// The shader compiler, loaded only now (part of Windows 10 and later; if
	// it is missing, the program still runs, just without the GPU).
	D3DCompile_Proc :: proc "system" (src: rawptr, size: uint, name: cstring, defines: rawptr, include: rawptr, entry, target: cstring, flags1, flags2: u32, code, errs: ^^d3dcommon.ID3DBlob) -> win32.HRESULT
	lib := win32.LoadLibraryW(win32.L("d3dcompiler_47.dll"))
	if lib == nil { state.why_not = "no shader compiler (d3dcompiler_47.dll)"; shutdown_locked(); return }
	compile := D3DCompile_Proc(win32.GetProcAddress(lib, "D3DCompile"))
	if compile == nil { state.why_not = "no D3DCompile in d3dcompiler_47.dll"; shutdown_locked(); return }
	code, errs: ^d3dcommon.ID3DBlob
	src := RASTER_HLSL
	if compile(raw_data(src), uint(len(src)), "raster", nil, nil, "main", "cs_5_0", 0, 0, &code, &errs) < 0 {
		state.why_not = "the compute shader did not compile"
		if errs != nil { state.why_not = fmt.aprintf("the compute shader did not compile: %s", string(([^]u8)(errs->GetBufferPointer())[:errs->GetBufferSize()])); errs->Release() }
		shutdown_locked()
		return
	}
	defer code->Release()
	if state.dev->CreateComputeShader(code->GetBufferPointer(), code->GetBufferSize(), nil, &state.raster) < 0 {
		state.why_not = "the compute shader could not be created"
		shutdown_locked()
		return
	}
	cdesc := d3d11.BUFFER_DESC{ByteWidth = 16, Usage = .DEFAULT, BindFlags = {.CONSTANT_BUFFER}}
	if state.dev->CreateBuffer(&cdesc, nil, &state.cbuf) < 0 {
		state.why_not = "no constant buffer"
		shutdown_locked()
		return
	}
	state.ok = true
	// Trust it only if it agrees with the CPU, bit for bit.
	if !raster_check() {
		state.ok = false
		if state.why_not == "" do state.why_not = "its rasterising differs from the CPU's"
		shutdown_locked()
	}
}

@(private = "file")
shutdown_locked :: proc() {
	release(&state.verts_srv); release(&state.verts)
	release(&state.tris_srv); release(&state.tris)
	release(&state.bits_uav); release(&state.bits)
	release(&state.staging)
	release(&state.cbuf)
	release(&state.raster)
	release(&state.ctx)
	release(&state.dev)
	state.verts_cap, state.tris_cap, state.bits_cap, state.staging_cap = 0, 0, 0, 0
}

// Whether the GPU is used, and its name (or why not).
status :: proc() -> (used: bool, what: string) {
	sync.once_do(&state.once, device_init)
	return state.ok, state.ok ? state.name : state.why_not
}

raster_calls :: proc() -> int { return state.calls }

// Structured buffer of `stride`-byte elements, at least `need` of them.
@(private = "file")
ensure_srv :: proc(buf: ^^d3d11.IBuffer, srv: ^^d3d11.IShaderResourceView, cap: ^int, need, stride: int) -> bool {
	if cap^ >= need && buf^ != nil do return true
	release(srv); release(buf)
	n := max(need, 2 * cap^, 4096)
	desc := d3d11.BUFFER_DESC{ByteWidth = u32(n * stride), Usage = .DEFAULT, BindFlags = {.SHADER_RESOURCE}, MiscFlags = {.BUFFER_STRUCTURED}, StructureByteStride = u32(stride)}
	if state.dev->CreateBuffer(&desc, nil, buf) < 0 do return false
	sd := d3d11.SHADER_RESOURCE_VIEW_DESC{Format = .UNKNOWN, ViewDimension = .BUFFER}
	sd.Buffer.FirstElement = 0
	sd.Buffer.NumElements = u32(n)
	if state.dev->CreateShaderResourceView((^d3d11.IResource)(buf^), &sd, srv) < 0 do return false
	cap^ = n
	return true
}

@(private = "file")
ensure_bits :: proc(need_words: int) -> bool {
	if state.bits_cap < need_words || state.bits == nil {
		release(&state.bits_uav); release(&state.bits)
		n := max(need_words, 2 * state.bits_cap, 1 << 16)
		desc := d3d11.BUFFER_DESC{ByteWidth = u32(4 * n), Usage = .DEFAULT, BindFlags = {.UNORDERED_ACCESS}, MiscFlags = {.BUFFER_STRUCTURED}, StructureByteStride = 4}
		if state.dev->CreateBuffer(&desc, nil, &state.bits) < 0 do return false
		ud := d3d11.UNORDERED_ACCESS_VIEW_DESC{Format = .UNKNOWN, ViewDimension = .BUFFER}
		ud.Buffer.FirstElement = 0
		ud.Buffer.NumElements = u32(n)
		if state.dev->CreateUnorderedAccessView((^d3d11.IResource)(state.bits), &ud, &state.bits_uav) < 0 do return false
		state.bits_cap = n
	}
	if state.staging_cap < need_words || state.staging == nil {
		release(&state.staging)
		n := max(need_words, 2 * state.staging_cap, 1 << 16)
		desc := d3d11.BUFFER_DESC{ByteWidth = u32(4 * n), Usage = .STAGING, CPUAccessFlags = {.READ}}
		if state.dev->CreateBuffer(&desc, nil, &state.staging) < 0 do return false
		state.staging_cap = n
	}
	return true
}

// Rasterises `tris` (each at most RASTER_GPU_SPAN texels across) into `bits`
// (w x h texels, `words` u64 per row), ORing into what is there. False if the
// GPU can't (the caller then does it on the CPU).
device_raster :: proc(verts: [][2]i32, tris: [][3]i32, w, h: i32, bits: []u64, words: i32) -> bool {
	sync.once_do(&state.once, device_init)
	if off_for_test || !state.ok || len(tris) == 0 || len(verts) == 0 do return false
	t_wait := time.tick_now()
	sync.mutex_lock(&state.mutex)
	defer sync.mutex_unlock(&state.mutex)
	wait_ns += i64(time.tick_since(t_wait))
	if !state.ok do return false
	t_work := time.tick_now()
	defer work_ns += i64(time.tick_since(t_work))
	return raster_core(verts, tris, w, h, bits, words)
}

// device_raster's work; the caller holds the lock (or is device_init).
@(private = "file")
raster_core :: proc(verts: [][2]i32, tris: [][3]i32, w, h: i32, bits: []u64, words: i32) -> bool {
	n_words := int(h) * int(words) * 2 // u32 words
	if !ensure_srv(&state.verts, &state.verts_srv, &state.verts_cap, len(verts), 8) || !ensure_srv(&state.tris, &state.tris_srv, &state.tris_cap, len(tris), 12) || !ensure_bits(n_words) {
		state.ok = false
		state.why_not = "out of GPU memory"
		return false
	}
	c := state.ctx
	vbox := d3d11.BOX{0, 0, 0, u32(8 * len(verts)), 1, 1}
	c->UpdateSubresource((^d3d11.IResource)(state.verts), 0, &vbox, raw_data(verts), 0, 0)
	tbox := d3d11.BOX{0, 0, 0, u32(12 * len(tris)), 1, 1}
	c->UpdateSubresource((^d3d11.IResource)(state.tris), 0, &tbox, raw_data(tris), 0, 0)
	cb := [4]u32{u32(len(tris)), u32(w), u32(h), u32(2 * words)}
	c->UpdateSubresource((^d3d11.IResource)(state.cbuf), 0, nil, &cb, 0, 0)
	zero := [4]u32{}
	c->ClearUnorderedAccessViewUint(state.bits_uav, &zero)
	c->CSSetShader(state.raster, nil, 0)
	srvs := [2]^d3d11.IShaderResourceView{state.verts_srv, state.tris_srv}
	c->CSSetShaderResources(0, 2, &srvs[0])
	uav := state.bits_uav
	c->CSSetUnorderedAccessViews(0, 1, &uav, nil)
	cbuf := state.cbuf
	c->CSSetConstantBuffers(0, 1, &cbuf)
	c->Dispatch(u32((len(tris) + 63) / 64), 1, 1)
	// Unbind, copy the used part back.
	nil_uav: ^d3d11.IUnorderedAccessView
	c->CSSetUnorderedAccessViews(0, 1, &nil_uav, nil)
	box := d3d11.BOX{0, 0, 0, u32(4 * n_words), 1, 1}
	c->CopySubresourceRegion((^d3d11.IResource)(state.staging), 0, 0, 0, 0, (^d3d11.IResource)(state.bits), 0, &box)
	mapped: d3d11.MAPPED_SUBRESOURCE
	if c->Map((^d3d11.IResource)(state.staging), 0, .READ, {}, &mapped) < 0 {
		state.ok = false
		state.why_not = "could not read the GPU's result"
		return false
	}
	src := ([^]u64)(mapped.pData)[:n_words / 2]
	for i in 0 ..< len(src) do bits[i] |= src[i]
	c->Unmap((^d3d11.IResource)(state.staging), 0)
	state.calls += 1
	return true
}

// A fixed test set (small and needle-thin triangles, both windings, shared
// edges, triangles at the borders), rasterised on both; true if identical.
@(private = "file")
raster_check :: proc() -> bool {
	w, h := i32(300), i32(170)
	words := (w + 63) / 64
	verts := make([dynamic][2]i32, context.temp_allocator)
	tris := make([dynamic][3]i32, context.temp_allocator)
	rng: u64 = 0x9e3779b97f4a7c15
	next :: proc(r: ^u64) -> u64 { r^ ~= r^ << 13; r^ ~= r^ >> 7; r^ ~= r^ << 17; return r^ }
	for _ in 0 ..< 3000 {
		size := i32(1 + next(&rng) % 40) * RASTER_ONE
		ox := i32(next(&rng) % u64(w * RASTER_ONE))
		oy := i32(next(&rng) % u64(h * RASTER_ONE))
		base := i32(len(verts))
		for _ in 0 ..< 3 do append(&verts, [2]i32{clamp(ox + i32(next(&rng) % u64(size)) - size / 2, 0, w * RASTER_ONE - 1), clamp(oy + i32(next(&rng) % u64(size)) - size / 2, 0, h * RASTER_ONE - 1)})
		append(&tris, [3]i32{base, base + 1, base + 2})
	}
	// Thin and degenerate ones.
	append(&verts, [2]i32{1000, 1000}, [2]i32{60000, 1000}, [2]i32{30000, 1001}, [2]i32{5000, 5000})
	n := i32(len(verts))
	append(&tris, [3]i32{n - 4, n - 3, n - 2}, [3]i32{n - 4, n - 4, n - 1}, [3]i32{n - 2, n - 3, n - 4})
	a := make([]u64, int(words) * int(h), context.temp_allocator)
	b := make([]u64, int(words) * int(h), context.temp_allocator)
	for t in tris do raster_tri({verts[t[0]], verts[t[1]], verts[t[2]]}, w, h, a, words)
	// No lock needed: init runs once, before anyone else can use the GPU.
	saved := state.calls
	if !raster_core(verts[:], tris[:], w, h, b, words) do return false
	state.calls = saved
	for i in 0 ..< len(a) do if a[i] != b[i] do return false
	return true
}

// Trace: time waiting for the GPU's lock, and inside GPU calls (ns, all threads).
wait_ns, work_ns: i64
off_for_test: bool // selftest: the same unwrap without the GPU

// Set before the first use to keep the GPU off; the text is the reason
// `status` gives (e.g. "switched off (MYTOOL_GPU=0)").
disabled: string
