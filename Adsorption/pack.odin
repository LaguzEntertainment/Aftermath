package adsorption

// The packing core: no window, no raylib, used by the GUI, the command line
// and the batch runner alike.
//
// Channel packing puts separate maps of one material (ambient occlusion,
// roughness, metallic, height...) into the R, G, B and A channels of one
// texture. For every output pixel and every output channel it takes the
// chosen value of the chosen source (R, G, B, A or luminance), resized to
// the output's size, optionally inverted and combined with a second source,
// or a constant when the channel has no source. Packing is not atlasing: the
// pixel grid stays the same, only the channels are filled from different
// files.
//
// Values are copied as stored, with no sRGB conversion either way: packed
// maps are data (linear), and a colour map routed into RGB stays exactly the
// colour it was. Which colour space the packed file should be imported with
// is a property of the preset (Colour_Space), shown to the user, never
// applied to the pixels.
//
// Same input, same bits (Aftermath/DESIGN.md §5): the resampling weights
// depend only on the sizes, every output pixel is computed on its own, and
// par.parallel_for splits rows by size only.

import "core:math"
import "core:sync"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "aftermath:bitmap"
import "aftermath:par"

// What a map holds. Presets name the map each channel wants, so a dropped
// material set fills the channels by itself.
Semantic :: enum u8 {
	None, // a channel of your own: no map is looked for
	Albedo,
	Normal,
	AO,
	Roughness,
	Smoothness, // glossiness: 1 - roughness
	Metallic,
	Height,
	Opacity,
	Specular,
	Emissive,
	Cavity,
	Curvature,
	Thickness,
	Mask,
}

SEMANTIC_NAMES := [Semantic]string {
	.None       = "Custom",
	.Albedo     = "Albedo",
	.Normal     = "Normal",
	.AO         = "Ambient occlusion",
	.Roughness  = "Roughness",
	.Smoothness = "Smoothness",
	.Metallic   = "Metallic",
	.Height     = "Height",
	.Opacity    = "Opacity",
	.Specular   = "Specular",
	.Emissive   = "Emissive",
	.Cavity     = "Cavity",
	.Curvature  = "Curvature",
	.Thickness  = "Thickness",
	.Mask       = "Mask",
}

// The names in preset files and on the command line.
SEMANTIC_KEYS := [Semantic]string {
	.None = "none", .Albedo = "albedo", .Normal = "normal", .AO = "ao", .Roughness = "roughness",
	.Smoothness = "smoothness", .Metallic = "metallic", .Height = "height", .Opacity = "opacity",
	.Specular = "specular", .Emissive = "emissive", .Cavity = "cavity", .Curvature = "curvature",
	.Thickness = "thickness", .Mask = "mask",
}

// Which value of a source pixel a channel takes.
Pick :: enum u8 { R, G, B, A, Luma }

PICK_KEYS := [Pick]string{.R = "r", .G = "g", .B = "b", .A = "a", .Luma = "l"}

// How a second source is combined with the first (a, b: their values).
Combine :: enum u8 {
	None,
	Multiply, // a * b (AO times cavity)
	Min,
	Max,
	Add, // a + b, clamped
	Average,
	Bits, // two maps in one channel: a in the high bits, b in the low bits (4 + 4 of 8, or 8 + 8 of 16)
}

COMBINE_KEYS := [Combine]string{.None = "none", .Multiply = "multiply", .Min = "min", .Max = "max", .Add = "add", .Average = "average", .Bits = "bits"}

// The packed texture's size.
Size_Policy :: enum u8 {
	Largest, // the largest input's size
	Smallest, // the smallest input's size
	Custom, // the long side a given number of pixels (the inputs' aspect)
}

SIZE_KEYS := [Size_Policy]string{.Largest = "largest", .Smallest = "smallest", .Custom = "custom"}

// The range of a custom size's long side.
SIZE_MIN :: 1
SIZE_MAX :: 16384

// Reads a size: largest, smallest, a number of pixels or 1k/2k/4k/8k.
size_parse :: proc(v: string) -> (policy: Size_Policy, px: int, ok: bool) {
	s := strings.to_lower(strings.trim_space(v), context.temp_allocator)
	switch s {
	case "largest": return .Largest, 0, true
	case "smallest": return .Smallest, 0, true
	}
	mul := 1
	if strings.has_suffix(s, "k") { mul = 1024; s = s[:len(s) - 1] }
	n, n_ok := strconv.parse_int(s)
	if !n_ok || n * mul < SIZE_MIN || n * mul > SIZE_MAX do return
	return .Custom, n * mul, true
}

// How the packed file should be imported: a hint for the user, never applied
// to the pixels.
Colour_Space :: enum u8 {
	Linear, // sRGB off: data in every channel (ORM, masks, normals)
	Srgb, // colour in RGB (sRGB on), data in A (A is linear in every GPU format)
}

COLOUR_KEYS := [Colour_Space]string{.Linear = "linear", .Srgb = "srgb"}

// One output channel's recipe.
Slot_Def :: struct {
	kind:          Semantic, // the map it wants (filled from a dropped material set)
	pick:          Pick, // which value of that map
	invert:        bool, // 1 - value
	empty:         f32, // the value written when no map is assigned (0..1)
	fill:          f32, // how strongly the map's transparent parts take the empty value (0..1; 1: fully)
	mix:           f32, // how far the whole map is mixed towards the empty value (0..1; 0: not at all)
	combine:       Combine, // with a second map
	second_kind:   Semantic,
	second_pick:   Pick,
	second_invert: bool,
}

// A map's value with the empty value laid under its transparent parts
// (alpha a, `fill` strong), then mixed towards it by `mix`.
apply_empty :: #force_inline proc "contextless" (v, a: f32, d: Slot_Def) -> f32 {
	e := clamp(d.empty, 0, 1)
	cover := 1 - clamp(d.fill, 0, 1) * (1 - a)
	out := e + (v - e) * cover
	return out + (e - out) * clamp(d.mix, 0, 1)
}

// Whether the empty value is laid under the map's transparent parts: the
// map has some, and the channel doesn't take the alpha itself.
fills_transparency :: proc(s: ^Source, pick: Pick) -> bool {
	return s != nil && s.transparent && pick != .A
}

CHANNEL_NAMES := [4]string{"R", "G", "B", "A"}

// ---------------------------------------------------------------------------
// Sources: loaded images, kept as RGBA 16-bit (lossless for 8- and 16-bit
// files and half the memory of floats). Shared by the channels that use
// them, counted.

Source :: struct {
	path:     string, // owned
	w, h:     int,
	channels: int, // in the file (1 grey, 2 grey + alpha, 3, 4)
	bits16:   bool,
	px:       []u16, // RGBA
	transparent: bool, // some pixel's alpha is below 1
	refs:     int,
	id:       u64, // unique per load (preview caches tell sources apart by it)
}

// Loads an image file. why: the loader's reason when it fails.
source_load :: proc(path: string) -> (s: ^Source, why: string) {
	img, ok := bitmap.image_load(path)
	if !ok do return nil, bitmap.load_error
	defer bitmap.image_destroy(&img)
	s = new(Source)
	s.path = strings.clone(path)
	s.w, s.h, s.channels, s.bits16 = img.w, img.h, img.channels, img.bits16
	s.px = make([]u16, len(img.px))
	for v, i in img.px do s.px[i] = u16(clamp(v, 0, 1) * 65535 + 0.5)
	s.transparent = find_transparency(s)
	s.refs = 1
	s.id = sync.atomic_add(&source_serial, 1) + 1
	return s, ""
}

// A source made in memory (tests): w x h, RGBA values 0..1.
source_from_floats :: proc(w, h: int, rgba: []f32, name := "memory") -> ^Source {
	s := new(Source)
	s.path = strings.clone(name)
	s.w, s.h, s.channels = w, h, 4
	s.px = make([]u16, w * h * 4)
	for v, i in rgba do s.px[i] = u16(clamp(v, 0, 1) * 65535 + 0.5)
	s.transparent = find_transparency(s)
	s.refs = 1
	s.id = sync.atomic_add(&source_serial, 1) + 1
	return s
}

@(private = "file")
find_transparency :: proc(s: ^Source) -> bool {
	if s.channels != 2 && s.channels != 4 do return false
	for i := 3; i < len(s.px); i += 4 do if s.px[i] < 65535 do return true
	return false
}

@(private = "file") source_serial: u64

source_retain :: proc(s: ^Source) -> ^Source {
	if s != nil do s.refs += 1
	return s
}

source_release :: proc(s: ^^Source) {
	if s^ == nil do return
	s^.refs -= 1
	if s^.refs <= 0 {
		delete(s^.path)
		delete(s^.px)
		free(s^)
	}
	s^ = nil
}

source_has_alpha :: proc(s: ^Source) -> bool { return s != nil && (s.channels == 2 || s.channels == 4) }

// True when R, G and B are equal everywhere (a grey map saved as RGB).
source_is_grey :: proc(s: ^Source) -> bool {
	if s.channels <= 2 do return true
	for i := 0; i < s.w * s.h; i += 1 {
		p := s.px[i * 4:][:3]
		if p[0] != p[1] || p[1] != p[2] do return false
	}
	return true
}

// One value of every pixel, at the source's size, 0..1.
@(private = "file")
extract :: proc(s: ^Source, pick: Pick, allocator := context.allocator) -> []f32 {
	n := s.w * s.h
	out := make([]f32, n, allocator)
	K :: 1.0 / 65535.0
	switch pick {
	case .R, .G, .B, .A:
		c := int(pick)
		for i in 0 ..< n do out[i] = f32(s.px[i * 4 + c]) * K
	case .Luma:
		// Rec. 709 weights on the stored values (no sRGB decoding: a grey map
		// stays exactly itself).
		for i in 0 ..< n {
			p := s.px[i * 4:][:3]
			out[i] = (0.2126 * f32(p[0]) + 0.7152 * f32(p[1]) + 0.0722 * f32(p[2])) * K
		}
	}
	return out
}

// ---------------------------------------------------------------------------
// Resampling: separable, a tent filter as wide as the scale when shrinking
// (every source pixel counts, no aliasing) and bilinear when enlarging; the
// edges are clamped. Equal sizes copy exactly.

@(private = "file")
Taps :: struct {
	start: []int, // first source index per output index
	count: []int,
	first: []int, // into weights
	weights: []f32,
}

@(private = "file")
taps_make :: proc(n_in, n_out: int, allocator := context.temp_allocator) -> Taps {
	t: Taps
	t.start = make([]int, n_out, allocator)
	t.count = make([]int, n_out, allocator)
	t.first = make([]int, n_out, allocator)
	scale := f64(n_in) / f64(n_out)
	support := max(1.0, scale)
	ws := make([dynamic]f32, allocator)
	for o in 0 ..< n_out {
		centre := (f64(o) + 0.5) * scale - 0.5
		lo := int(math.floor(centre - support)) + 1
		hi := int(math.floor(centre + support))
		t.first[o] = len(ws)
		t.start[o] = lo
		sum: f64
		for j in lo ..= hi do sum += max(0, 1 - abs(f64(j) - centre) / support)
		for j in lo ..= hi do append(&ws, f32(max(0, 1 - abs(f64(j) - centre) / support) / sum))
		t.count[o] = hi - lo + 1
	}
	t.weights = ws[:]
	return t
}

@(private = "file")
Resample_Job :: struct {
	src, dst: []f32,
	sw, sh, dw, dh: int,
	taps: Taps,
}

// A plane of sw x sh values resized to dw x dh. Allocated with `allocator`.
resample :: proc(src: []f32, sw, sh, dw, dh: int, allocator := context.allocator) -> []f32 {
	out := make([]f32, dw * dh, allocator)
	if sw == dw && sh == dh {
		copy(out, src)
		return out
	}
	// Horizontal pass into tmp (dw x sh), then vertical into out.
	tmp := make([]f32, dw * sh)
	defer delete(tmp)
	h := Resample_Job{src = src, dst = tmp, sw = sw, sh = sh, dw = dw, dh = sh, taps = taps_make(sw, dw)}
	par.parallel_for(sh, &h, proc(data: rawptr, begin, end, _: int) {
		j := (^Resample_Job)(data)
		for y in begin ..< end {
			row := j.src[y * j.sw:][:j.sw]
			for x in 0 ..< j.dw {
				acc: f32
				st, n, f := j.taps.start[x], j.taps.count[x], j.taps.first[x]
				for k in 0 ..< n do acc += row[clamp(st + k, 0, j.sw - 1)] * j.taps.weights[f + k]
				j.dst[y * j.dw + x] = acc
			}
		}
	}, 16)
	v := Resample_Job{src = tmp, dst = out, sw = dw, sh = sh, dw = dw, dh = dh, taps = taps_make(sh, dh)}
	par.parallel_for(dh, &v, proc(data: rawptr, begin, end, _: int) {
		j := (^Resample_Job)(data)
		for y in begin ..< end {
			st, n, f := j.taps.start[y], j.taps.count[y], j.taps.first[y]
			dst := j.dst[y * j.dw:][:j.dw]
			for x in 0 ..< j.dw {
				acc: f32
				for k in 0 ..< n do acc += j.src[clamp(st + k, 0, j.sh - 1) * j.sw + x] * j.taps.weights[f + k]
				dst[x] = acc
			}
		}
	}, 16)
	return out
}

// One value of a source at the given size. Allocated.
source_plane :: proc(s: ^Source, pick: Pick, w, h: int, allocator := context.allocator) -> []f32 {
	raw := extract(s, pick, allocator)
	if s.w == w && s.h == h do return raw
	defer delete(raw, allocator)
	return resample(raw, s.w, s.h, w, h, allocator)
}

// ---------------------------------------------------------------------------
// Packing

// One output channel: its recipe and the maps assigned to it (nil: none).
Slot_Input :: struct {
	def:            Slot_Def,
	src, second:    ^Source,
}

// The packed texture's size for the given inputs (nil entries are skipped).
// ok is false when the size depends on inputs and there are none.
// px: the long side for .Custom.
target_size :: proc(srcs: []^Source, policy: Size_Policy, px: int) -> (w, h: int, ok: bool) {
	best: ^Source
	for s in srcs {
		if s == nil do continue
		if best == nil do best = s
		else if policy == .Smallest && s.w * s.h < best.w * best.h do best = s
		else if policy != .Smallest && s.w * s.h > best.w * best.h do best = s
	}
	fixed := policy == .Custom ? clamp(px, SIZE_MIN, SIZE_MAX) : 0
	if fixed == 0 {
		if best == nil do return 0, 0, false
		return best.w, best.h, true
	}
	if best == nil do return fixed, fixed, true
	// The long side is `fixed`; the short one keeps the aspect.
	if best.w >= best.h do return fixed, max(1, int(math.round(f64(fixed) * f64(best.h) / f64(best.w)))), true
	return max(1, int(math.round(f64(fixed) * f64(best.w) / f64(best.h)))), fixed, true
}

// The sources of the inputs, for target_size.
input_sources :: proc(inputs: []Slot_Input, allocator := context.temp_allocator) -> []^Source {
	out := make([dynamic]^Source, allocator)
	for s in inputs do append(&out, s.src, s.second)
	return out[:]
}

// Combines two values; levels: 16 for 8-bit output, 256 for 16-bit (Bits).
combine_values :: #force_inline proc "contextless" (a, b: f32, c: Combine, levels: f32) -> f32 {
	switch c {
	case .None: return a
	case .Multiply: return a * b
	case .Min: return min(a, b)
	case .Max: return max(a, b)
	case .Add: return min(a + b, 1)
	case .Average: return (a + b) * 0.5
	case .Bits:
		hi := math.round(clamp(a, 0, 1) * (levels - 1))
		lo := math.round(clamp(b, 0, 1) * (levels - 1))
		return (hi * levels + lo) / (levels * levels - 1)
	}
	return a
}

// One output channel at w x h. Allocated.
pack_channel :: proc(in_: Slot_Input, w, h: int, bits16: bool, allocator := context.allocator) -> []f32 {
	d := in_.def
	if in_.src == nil {
		out := make([]f32, w * h, allocator)
		slice.fill(out, clamp(d.empty, 0, 1))
		return out
	}
	out := source_plane(in_.src, d.pick, w, h, allocator)
	if d.invert do for &v in out do v = 1 - v
	// The empty value under the transparent parts, and mixed in.
	if fills_transparency(in_.src, d.pick) && d.fill > 0 {
		a := source_plane(in_.src, .A, w, h, allocator)
		defer delete(a, allocator)
		for &v, i in out do v = apply_empty(v, a[i], d)
	} else if d.mix > 0 {
		for &v in out do v = apply_empty(v, 1, d)
	}
	if in_.second != nil && d.combine != .None {
		b := source_plane(in_.second, d.second_pick, w, h, allocator)
		defer delete(b, allocator)
		levels: f32 = bits16 ? 256 : 16
		for &v, i in out {
			bv := d.second_invert ? 1 - b[i] : b[i]
			v = combine_values(v, bv, d.combine, levels)
		}
	}
	for &v in out do v = clamp(v, 0, 1)
	return out
}

// The packed texture: channels 3 (no alpha) or 4, 8 or 16 bits when saved.
pack :: proc(inputs: [4]Slot_Input, w, h: int, alpha, bits16: bool) -> bitmap.Float_Image {
	img := bitmap.image_make(w, h, alpha ? 4 : 3)
	img.bits16 = bits16
	for c in 0 ..< 4 {
		if c == 3 && !alpha {
			for i in 0 ..< w * h do img.px[i * 4 + 3] = 1
			continue
		}
		plane := pack_channel(inputs[c], w, h, bits16)
		defer delete(plane)
		for v, i in plane do img.px[i * 4 + c] = v
	}
	return img
}

// ---------------------------------------------------------------------------
// File names: which map a file is, and what the packed file is called.
// Bricks076C_2K_Color.png, brick_wall_rough_2k.png, T_Rock_AO.tga... The
// kind is a word at the end of the name (after an optional resolution tag),
// separated by _ - . or a space.

Name_Info :: struct {
	base:   string, // the name without the map word and the resolution tag, as written
	res:    string, // the resolution tag (2K, 4096), as written; "" if none
	res_before: bool, // the tag stood before the map word (Bricks_2K_Color), not at the end
	kind:   Semantic,
	ok:     bool, // a map word was found
	packed: bool, // the name says it is a packed map already (ORM, mask map...): not an input
}

@(private = "file")
Token :: struct { text: string, kind: Semantic }

@(private = "file")
TOKENS := []Token {
	{"ambientocclusion", .AO}, {"ambient_occlusion", .AO}, {"occlusion", .AO}, {"ao", .AO}, {"occ", .AO},
	{"basecolor", .Albedo}, {"base_color", .Albedo}, {"basecolour", .Albedo}, {"albedo", .Albedo}, {"diffuse", .Albedo},
	{"colour", .Albedo}, {"color", .Albedo}, {"diff", .Albedo}, {"col", .Albedo}, {"alb", .Albedo}, {"bc", .Albedo},
	{"normalgl", .Normal}, {"normaldx", .Normal}, {"normal_gl", .Normal}, {"normal_dx", .Normal},
	{"nor_gl", .Normal}, {"nor_dx", .Normal}, {"normal", .Normal}, {"norm", .Normal}, {"nrm", .Normal}, {"nor", .Normal},
	{"roughness", .Roughness}, {"rough", .Roughness}, {"rgh", .Roughness},
	{"smoothness", .Smoothness}, {"smooth", .Smoothness}, {"glossiness", .Smoothness}, {"gloss", .Smoothness},
	{"metalness", .Metallic}, {"metallic", .Metallic}, {"metal", .Metallic}, {"mtl", .Metallic},
	{"displacement", .Height}, {"height", .Height}, {"disp", .Height}, {"bump", .Height}, {"parallax", .Height},
	{"opacity", .Opacity}, {"alpha", .Opacity}, {"transparency", .Opacity}, {"cutout", .Opacity},
	{"specular", .Specular}, {"spec", .Specular},
	{"emissive", .Emissive}, {"emission", .Emissive}, {"emit", .Emissive}, {"glow", .Emissive},
	{"cavity", .Cavity}, {"curvature", .Curvature}, {"curv", .Curvature},
	{"thickness", .Thickness}, {"translucency", .Thickness}, {"subsurface", .Thickness}, {"sss", .Thickness},
	{"mask", .Mask}, {"detail", .Mask},
}

// Names of maps that are packed already (and the suffixes Adsorption writes).
@(private = "file")
PACKED := []string {
	"orm", "arm", "rma", "mra", "mrao", "noh", "maskmap", "mask_map", "mods",
	"metallicsmoothness", "metallic_smoothness", "basecolorrough", "basecoloralpha",
	"specgloss", "packed", "nra", "basecolorheight", "fx", "or",
}

@(private = "file")
is_sep :: proc(c: u8) -> bool { return c == '_' || c == '-' || c == ' ' || c == '.' }

// What a file is, from its name. Temp-allocated strings (slices of the path).
// extra_packed: more suffixes that mark a packed map (the current preset's).
classify :: proc(path: string, extra_packed := "") -> (info: Name_Info) {
	stem := filepath.stem(path)
	lower := strings.to_lower(stem, context.temp_allocator)
	// A resolution tag at the end: _1k, _2K, _4k, _1024, _2048...
	cut_res :: proc(stem, lower: string) -> (string, string, string) {
		i := len(lower)
		for i > 0 && (lower[i - 1] == 'k' || (lower[i - 1] >= '0' && lower[i - 1] <= '9')) do i -= 1
		tag := lower[i:]
		if i > 0 && i < len(lower) && is_sep(lower[i - 1]) && tag[0] >= '1' && tag[0] <= '9' && (strings.has_suffix(tag, "k") ? len(tag) >= 2 : len(tag) >= 3) && strings.count(tag, "k") <= 1 {
			return stem[:i - 1], lower[:i - 1], stem[i:]
		}
		return stem, lower, ""
	}
	// A channel split off a packed texture (Bricks_ORM_R, brick_arm_2k_G):
	// named after the packed texture, so a repack is named like it.
	if n := len(lower); n >= 3 && is_sep(lower[n - 2]) && strings.index_byte("rgba", lower[n - 1]) >= 0 {
		_, rest, _ := cut_res(stem[:n - 2], lower[:n - 2])
		for p in PACKED {
			at := len(rest) - len(p)
			if at > 0 && strings.has_suffix(rest, p) && is_sep(rest[at - 1]) { stem, lower = stem[:n - 2], lower[:n - 2]; break }
		}
	}
	stem, lower, info.res = cut_res(stem, lower)
	info.base = stem
	ends_with_word :: proc(lower, word: string) -> bool {
		if !strings.has_suffix(lower, word) do return false
		start := len(lower) - len(word)
		return start > 0 && is_sep(lower[start - 1])
	}
	// The name without the map word; a resolution tag before it (ambientCG:
	// Bricks_2K_Color) counts too, and the packed name keeps it there.
	strip :: proc(info: ^Name_Info, stem, lower: string, word_len: int, cut_res: proc(stem, lower: string) -> (string, string, string)) {
		info.base = stem[:len(stem) - word_len - 1]
		if info.res != "" do return
		base, _, res := cut_res(info.base, lower[:len(lower) - word_len - 1])
		if res != "" do info.base, info.res, info.res_before = base, res, true
	}
	for p in PACKED do if ends_with_word(lower, p) { info.packed = true; strip(&info, stem, lower, len(p), cut_res); return }
	if extra := strings.to_lower(strings.trim_left(extra_packed, "_-. "), context.temp_allocator); extra != "" && ends_with_word(lower, extra) {
		info.packed = true
		strip(&info, stem, lower, len(extra), cut_res)
		return
	}
	best := -1
	for t, ti in TOKENS {
		if !ends_with_word(lower, t.text) do continue
		if best < 0 || len(t.text) > len(TOKENS[best].text) do best = ti
	}
	if best < 0 do return
	t := TOKENS[best]
	strip(&info, stem, lower, len(t.text), cut_res)
	info.kind = t.kind
	info.ok = true
	return
}

// The packed file's name for a material: Bricks + _ORM + 2K, the resolution
// tag where the maps had it (Bricks_2K_ORM.png, brick_wall_ORM_2k.png).
packed_name :: proc(base, res: string, res_before: bool, suffix: string, allocator := context.temp_allocator) -> string {
	if res == "" do return strings.concatenate({base, suffix, ".png"}, allocator)
	if res_before do return strings.concatenate({base, "_", res, suffix, ".png"}, allocator)
	return strings.concatenate({base, suffix, "_", res, ".png"}, allocator)
}

// The packed file's path for a map at `path`: next to it, named after the
// material with the suffix (Bricks_2K_Color.png -> Bricks_2K_ORM.png).
output_path :: proc(path, suffix: string, allocator := context.allocator) -> string {
	info := classify(path)
	p, _ := filepath.join({filepath.dir(path), packed_name(info.base, info.res, info.res_before, suffix)}, allocator)
	return p
}


// ---------------------------------------------------------------------------
// Filling channels from a material set

// A material's maps by kind (any may be nil). The maps are counted references.
Material :: [Semantic]^Source

material_clear :: proc(m: ^Material) {
	for &s in m do source_release(&s)
}

// The map a channel wanting `kind` gets from a material, and whether it must
// be inverted for that (roughness for smoothness and the other way round), or
// which value to take (an albedo's alpha for opacity).
material_pick :: proc(m: ^Material, kind: Semantic, pick: Pick) -> (src: ^Source, flip: bool, use_pick: Pick) {
	use_pick = pick
	if kind == .None do return
	if m[kind] != nil do return m[kind], false, pick
	#partial switch kind {
	case .Smoothness: if m[.Roughness] != nil do return m[.Roughness], true, pick
	case .Roughness: if m[.Smoothness] != nil do return m[.Smoothness], true, pick
	case .Opacity: if source_has_alpha(m[.Albedo]) do return m[.Albedo], false, .A
	}
	return
}

// The maps of a material set found next to `path` (one per kind; `path`
// itself wins its kind). Allocated paths.
find_siblings :: proc(path: string, allocator := context.allocator) -> (paths: [dynamic]string, kinds: [dynamic]Semantic) {
	paths = make([dynamic]string, allocator)
	kinds = make([dynamic]Semantic, allocator)
	me := classify(path)
	if !me.ok || me.packed {
		append(&paths, strings.clone(path, allocator))
		append(&kinds, me.kind)
		return
	}
	dir := filepath.dir(path)
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	append(&paths, strings.clone(path, allocator))
	append(&kinds, me.kind)
	if err != nil do return
	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
	for e in entries {
		if e.type == .Directory || !is_image_name(e.name) do continue
		if strings.equal_fold(e.name, filepath.base(path)) do continue
		info := classify(e.name)
		if !info.ok || info.packed || !strings.equal_fold(info.base, me.base) || !strings.equal_fold(info.res, me.res) do continue
		if slice.contains(kinds[:], info.kind) do continue
		full, _ := filepath.join({dir, e.name}, allocator)
		append(&paths, full)
		append(&kinds, info.kind)
	}
	return
}

IMAGE_EXTS :: []string{".png", ".jpg", ".jpeg", ".tga", ".bmp", ".psd", ".gif", ".hdr", ".pic"}

is_image_name :: proc(name: string) -> bool {
	return slice.contains(IMAGE_EXTS, strings.to_lower(filepath.ext(name), context.temp_allocator))
}

// ---------------------------------------------------------------------------
// Splitting: the reverse, one greyscale file per channel.

// Writes <stem>_R.png, _G, _B (and _A when the file has alpha) next to
// `path` (or into out_dir), each greyscale at the file's bit depth. Returns
// how many were written and, by channel, the files (temp-allocated, "" for
// none); why: what went wrong.
split_channels :: proc(path: string, out_dir := "") -> (written: int, files: [4]string, why: string) {
	s, load_why := source_load(path)
	if s == nil do return 0, {}, load_why
	defer source_release(&s)
	dir := out_dir != "" ? out_dir : filepath.dir(path)
	n := source_has_alpha(s) ? 4 : 3
	if s.channels <= 2 do n = source_has_alpha(s) ? 2 : 1 // grey: the grey (and its alpha)
	for k in 0 ..< n {
		c := k
		if s.channels <= 2 && k == 1 do c = 3
		img := bitmap.image_make(s.w, s.h, 1)
		img.bits16 = s.bits16
		for i in 0 ..< s.w * s.h {
			v := f32(s.px[i * 4 + c]) / 65535
			img.px[i * 4], img.px[i * 4 + 1], img.px[i * 4 + 2], img.px[i * 4 + 3] = v, v, v, 1
		}
		name := strings.concatenate({filepath.stem(path), "_", CHANNEL_NAMES[c], ".png"}, context.temp_allocator)
		p, _ := filepath.join({dir, name}, context.temp_allocator)
		ok := bitmap.image_save_png(img, p)
		bitmap.image_destroy(&img)
		if !ok do return written, files, p
		files[c] = p
		written += 1
	}
	return written, files, ""
}

// A copy of a source without its alpha (a colour or normal map taken from a
// packed file whose alpha holds another map).
source_without_alpha :: proc(s: ^Source) -> ^Source {
	out := new(Source)
	out^ = s^
	out.path = strings.clone(s.path)
	out.px = slice.clone(s.px)
	for i := 3; i < len(out.px); i += 4 do out.px[i] = 65535
	if out.channels == 4 do out.channels = 3
	if out.channels == 2 do out.channels = 1
	out.transparent = false
	out.refs = 1
	out.id = sync.atomic_add(&source_serial, 1) + 1
	return out
}
