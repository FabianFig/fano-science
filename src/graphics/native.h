#ifndef FANO_L03_NATIVE_H
#define FANO_L03_NATIVE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Internal interface. Caller owns input bytes/vertices; no retained path pointers.
 * Fonts borrow verified source bytes until close. Outline/image handles own
 * foreign allocations. Every handle has a matching close. No exceptions escape.
 * Status 0 OK, 1 memory, 2 invalid, 3 missing/unsupported glyph, 4 backend failure.
 * Path commands: 0 move, 1 line, 2 quadratic control + line endpoint,
 * 3 cubic control + cubic control + line endpoint, 4 close (coordinates zero).
 * RGBA is straight alpha in sRGB; backend stores premultiplied pixels internally.
 */
typedef struct { uint32_t op; double x,y; } FGVertex;
typedef struct { double r,g,b,a; } FGColor;
typedef struct { double x,y,w,h; } FGRect;
typedef struct { double advance,x0,y0,x1,y1; size_t vertices; } FGTextMetrics;
typedef struct { uint32_t gid, cluster; double x_offset, y_offset, x_advance, y_advance; } FGGlyph;
int fg_font_open(const void*,size_t,void**);
void fg_font_close(void*);
int fg_text(void*,const char*,size_t,double,FGTextMetrics*,void**);
int fg_text_glyphs(void*,const char*,size_t,double,FGTextMetrics*,FGGlyph*,size_t,size_t*,void**);
int fg_glyph_outline(void*,uint32_t,double,void**,size_t*);
int fg_outline_copy(void*,FGVertex*,size_t);
void fg_outline_close(void*);
int fg_image_open(int,int,double,void**);
int fg_draw(void*,const FGVertex*,size_t,FGColor,FGColor,double,int,int,const double*,size_t,const FGRect*);
int fg_draw_image(void*,const uint8_t*,size_t,int,int,FGRect,int,const FGRect*);
int fg_png(void*,const uint8_t**,size_t*);
void fg_image_close(void*);
void fg_memory(uint64_t*,uint64_t*);
#ifdef __cplusplus
}
#endif
#endif
