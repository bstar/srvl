cell_tile:     .res 2  ; flush pointers: this row in TILES, ATTRS and the two copies
cell_attr:     .res 2
shown_tile:    .res 2
shown_attr:    .res 2
map_row:       .res 2  ; row * 64, the word offset of this row in a plane map
rows_left:     .res 1
force:         .res 1  ; nonzero until the first full flush
enabled:       .res 1
back_bank:     .res 1
scratch:       .res 1
asset_ptr:     .res 2
asset_count:   .res 2
