package ozone

// Aftermath's UV types under OzoneUV's names (a file of its own: `uv` is a
// common local name elsewhere).

import "aftermath:uv"

Uv_Charts_Base :: uv.Charts
uv_charts_base_destroy :: uv.charts_destroy
uv_charts_base_clone :: uv.charts_clone
Uv_Atlas :: uv.Atlas
uv_atlas_destroy :: uv.atlas_destroy
Pack_Options :: uv.Pack_Options
MAX_MATERIAL_WEIGHTS :: uv.MAX_MATERIAL_WEIGHTS
Up_Axis :: uv.Up_Axis
up_vector :: uv.up_vector
Packer :: uv.Packer
Material_Squares :: uv.Material_Squares
Stack_Tile :: uv.Stack_Tile
uv_atlas_clear :: uv.atlas_clear

// Aftermath's packer and measuring.
Pack_Layout :: uv.Pack_Layout
pack_layout_destroy :: uv.pack_layout_destroy
Coarse_Layout :: uv.Coarse_Layout
coarse_layout_destroy :: uv.coarse_layout_destroy
pack_estimate_layout :: uv.pack_estimate_layout
pack_into_free_space :: uv.pack_into_free_space
charts_overlapping :: uv.charts_overlapping
udim_number :: uv.udim_number
face_weight :: uv.face_weight
measure :: uv.measure
measure_even :: uv.measure_even
round_density :: uv.round_density
singular_values_2x2 :: uv.singular_values_2x2
is_stacked :: uv.is_stacked
stack_shift :: uv.stack_shift
