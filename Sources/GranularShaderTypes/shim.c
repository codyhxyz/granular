// GranularShaderTypes is a header-only target. SwiftPM wants at least one
// translation unit, so here is one.
#include "include/GranularShaderTypes.h"

int gr_shader_types_link_anchor(void);
int gr_shader_types_link_anchor(void) { return GR_MAT_COUNT; }
