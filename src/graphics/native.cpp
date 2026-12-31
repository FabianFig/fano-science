#include "native.h"
#include <blend2d/blend2d.h>
#include <cmath>
#include <new>
struct Font { BLFontData data; BLFontFace face; };
struct Outline { BLPath path; };
struct Image { BLImage image; BLContext ctx; BLArray<uint8_t> png; };
static int check(BLResult r){return !r?0:r==BL_ERROR_OUT_OF_MEMORY?1:4;}
extern "C" int fg_font_open(const void* data,size_t n,void** out){
 *out=nullptr;if(!data||n==0||n>8*1024*1024)return 2;
 try{Font *p=new Font;BLResult r=p->data.create_from_data(data,n);if(!r)r=p->face.create_from_data(p->data,0);if(r){delete p;return check(r);}*out=p;return 0;}catch(...){return 1;}
}
extern "C" void fg_font_close(void* p){delete static_cast<Font*>(p);}
extern "C" int fg_text(void* handle,const char* text,size_t n,double size,FGTextMetrics* metrics,void** out){
 *out=nullptr;if(!handle||n>2048||!std::isfinite(size)||size<4||size>40)return 2;
 try{
  BLFont font;BLResult r=font.create_from_face(static_cast<Font*>(handle)->face,float(size));if(r)return check(r);
  BLGlyphBuffer gb;r=gb.set_utf8_text(text,n);if(!r)r=font.shape(gb);if(r)return check(r);
  for(size_t i=0;i<gb.size();i++)if(gb.content()[i]==0)return 3;
  BLTextMetrics tm;r=font.get_text_metrics(gb,tm);if(r)return check(r);
  Outline *p=new Outline;r=font.get_glyph_run_outlines(gb.glyph_run(),p->path);if(r){delete p;return check(r);}
  if(p->path.size()>65536){delete p;return 2;}
  *metrics={tm.advance.x,tm.bounding_box.x0,tm.bounding_box.y0,tm.bounding_box.x1,tm.bounding_box.y1,p->path.size()};*out=p;return 0;
 }catch(...){return 1;}
}
extern "C" int fg_text_glyphs(void* handle,const char* text,size_t n,double size,FGTextMetrics* metrics,FGGlyph* glyphs,size_t gcap,size_t* out_count,void** out){
 *out=nullptr;*out_count=0;if(!handle||n>2048||!std::isfinite(size)||size<4||size>72)return 2;
 try{
  BLFont font;BLResult r=font.create_from_face(static_cast<Font*>(handle)->face,float(size));if(r)return check(r);
  BLGlyphBuffer gb;r=gb.set_utf8_text(text,n);if(!r)r=font.shape(gb);if(r)return check(r);
  size_t count=gb.size();if(count>gcap)return 2;
  const uint32_t* content=gb.content();
  const BLGlyphInfo* infos=gb.info_data();
  const BLGlyphPlacement* places=gb.placement_data();
  for(size_t i=0;i<count;i++)if(content[i]==0)return 3;
  // Blend2D shape() populates glyph placements in font design units scaled by matrix.
  BLFontMetrics fm=font.metrics();
  const double scale=size/double(static_cast<Font*>(handle)->face.units_per_em());
  (void)fm;
  BLGlyphPlacement* adv=nullptr;
  BLGlyphPlacement adv_buf[256];
  if(!places){
   if(count>256)return 2;
   r=font.get_glyph_advances(content,sizeof(uint32_t),adv_buf,count);
   if(r)return check(r);
   adv=adv_buf;
  }
  BLTextMetrics tm;r=font.get_text_metrics(gb,tm);if(r)return check(r);
  for(size_t i=0;i<count;i++){
   const BLGlyphPlacement* pl=places?&places[i]:&adv[i];
   glyphs[i]={content[i],infos?infos[i].cluster:uint32_t(i),double(pl->placement.x)*scale,double(pl->placement.y)*scale,double(pl->advance.x)*scale,double(pl->advance.y)*scale};
  }
  *out_count=count;
  Outline *p=new Outline;r=font.get_glyph_run_outlines(gb.glyph_run(),p->path);if(r){delete p;return check(r);}
  if(p->path.size()>65536){delete p;return 2;}
  *metrics={tm.advance.x,tm.bounding_box.x0,tm.bounding_box.y0,tm.bounding_box.x1,tm.bounding_box.y1,p->path.size()};*out=p;return 0;
 }catch(...){return 1;}
}
extern "C" int fg_glyph_outline(void* handle,uint32_t gid,double size,void** out,size_t* out_vertices){
 *out=nullptr;*out_vertices=0;if(!handle||!std::isfinite(size)||size<1||size>144)return 2;
 try{
  BLFont font;BLResult r=font.create_from_face(static_cast<Font*>(handle)->face,float(size));if(r)return check(r);
  Outline *p=new Outline;r=font.get_glyph_outlines(gid,p->path);if(r){delete p;return check(r);}
  if(p->path.size()>65536){delete p;return 2;}
  *out_vertices=p->path.size();*out=p;return 0;
 }catch(...){return 1;}
}
extern "C" int fg_outline_copy(void* handle,FGVertex* out,size_t cap){
 if(!handle)return 2;const BLPath& p=static_cast<Outline*>(handle)->path;if(cap<p.size())return 2;
 for(size_t i=0;i<p.size();i++){
  unsigned cmd=p.command_data()[i];if(cmd==BL_PATH_CMD_CONIC||cmd==BL_PATH_CMD_WEIGHT)return 3;
  unsigned op=cmd==BL_PATH_CMD_CUBIC?3:cmd==BL_PATH_CMD_CLOSE?4:cmd;
  double x=op==4?0:p.vertex_data()[i].x,y=op==4?0:p.vertex_data()[i].y;
  if(!std::isfinite(x)||!std::isfinite(y))return 4;out[i]={op,x,y};
 }return 0;
}
extern "C" void fg_outline_close(void* p){delete static_cast<Outline*>(p);}
extern "C" int fg_image_open(int w,int h,double scale,void** out){
 *out=nullptr;if(w<1||h<1||w>4096||h>4096||int64_t(w)*h>16000000||!std::isfinite(scale)||scale<=0)return 2;
 try{Image *p=new Image;BLResult r=p->image.create(w,h,BL_FORMAT_PRGB32);BLContextCreateInfo ci{};ci.thread_count=0;
  if(!r)r=p->ctx.begin(p->image,ci);if(!r)r=p->ctx.clear_all();if(!r)r=p->ctx.scale(scale);
  if(r){delete p;return check(r);}*out=p;return 0;
 }catch(...){return 1;}
}
static bool color(FGColor c){return std::isfinite(c.r)&&std::isfinite(c.g)&&std::isfinite(c.b)&&std::isfinite(c.a)&&c.r>=0&&c.r<=1&&c.g>=0&&c.g<=1&&c.b>=0&&c.b<=1&&c.a>=0&&c.a<=1;}
extern "C" int fg_draw(void* handle,const FGVertex* v,size_t count,FGColor stroke,FGColor fill,double width,int join,int cap,const double* dash,size_t dn,const FGRect* clip){
 if(!handle||count>65536||dn!=0||!color(stroke)||!color(fill)||!std::isfinite(width)||width<0||width>20||join<0||join>2||cap<0||cap>2)return 2;
 for(size_t i=0;i<count;i++)if(!std::isfinite(v[i].x)||!std::isfinite(v[i].y))return 2;
 if(clip&&(!std::isfinite(clip->x)||!std::isfinite(clip->y)||!std::isfinite(clip->w)||!std::isfinite(clip->h)||clip->w<0||clip->h<0))return 2;
 try{
  Image *p=static_cast<Image*>(handle);BLPath path;BLResult r=0;
  for(size_t i=0;i<count;){
   auto q=v[i];if(!std::isfinite(q.x)||!std::isfinite(q.y))return 2;
   if(q.op==0){r=path.move_to(q.x,q.y);i++;}else if(q.op==1){r=path.line_to(q.x,q.y);i++;}
   else if(q.op==2&&i+1<count){r=path.quad_to(q.x,q.y,v[i+1].x,v[i+1].y);i+=2;}
   else if(q.op==3&&i+2<count){r=path.cubic_to(q.x,q.y,v[i+1].x,v[i+1].y,v[i+2].x,v[i+2].y);i+=3;}
   else if(q.op==4){r=path.close();i++;}else return 2;
   if(r)return check(r);
  }
  r=p->ctx.save();if(r)return check(r);
  if(clip)r=p->ctx.clip_to_rect(BLRect(clip->x,clip->y,clip->w,clip->h));
  if(!r&&fill.a>0)r=p->ctx.fill_path(path,BLRgba(fill.r,fill.g,fill.b,fill.a));
  if(!r&&stroke.a>0&&width>0){
   r=p->ctx.set_stroke_width(width);if(!r)r=p->ctx.set_stroke_join(join==0?BL_STROKE_JOIN_MITER_BEVEL:join==1?BL_STROKE_JOIN_ROUND:BL_STROKE_JOIN_BEVEL);
   if(!r)r=p->ctx.set_stroke_caps(cap==0?BL_STROKE_CAP_BUTT:cap==1?BL_STROKE_CAP_ROUND:BL_STROKE_CAP_SQUARE);
   (void)dash;
   if(!r)r=p->ctx.stroke_path(path,BLRgba(stroke.r,stroke.g,stroke.b,stroke.a));
  }
  BLResult restored=p->ctx.restore();return check(r?r:restored);
 }catch(...){return 1;}
}
extern "C" int fg_draw_image(void* handle,const uint8_t* rgba,size_t rgba_len,int px_w,int px_h,FGRect dst,int interp,const FGRect* clip){
 if(!handle||!rgba||px_w<1||px_h<1||px_w>4096||px_h>4096)return 2;
 size_t need=size_t(px_w)*size_t(px_h)*4;if(rgba_len!=need)return 2;
 if(!std::isfinite(dst.x)||!std::isfinite(dst.y)||!std::isfinite(dst.w)||!std::isfinite(dst.h)||dst.w<=0||dst.h<=0)return 2;
 if(clip&&(!std::isfinite(clip->x)||!std::isfinite(clip->y)||!std::isfinite(clip->w)||!std::isfinite(clip->h)||clip->w<0||clip->h<0))return 2;
 try{
  Image *p=static_cast<Image*>(handle);
  BLImage src;BLResult r=src.create(px_w,px_h,BL_FORMAT_PRGB32);if(r)return check(r);
  BLImageData data{};r=src.make_mutable(&data);if(r)return check(r);
  for(int y=0;y<px_h;y++){
   uint8_t* row=static_cast<uint8_t*>(data.pixel_data)+ptrdiff_t(y)*data.stride;
   const uint8_t* srow=rgba+size_t(y)*size_t(px_w)*4;
   for(int x=0;x<px_w;x++){
    uint32_t cr=srow[x*4+0],cg=srow[x*4+1],cb=srow[x*4+2],ca=srow[x*4+3];
    uint32_t pr=(cr*ca+127u)/255u,pg=(cg*ca+127u)/255u,pb=(cb*ca+127u)/255u;
    row[x*4+0]=uint8_t(pb);row[x*4+1]=uint8_t(pg);row[x*4+2]=uint8_t(pr);row[x*4+3]=uint8_t(ca);
   }
  }
  BLPattern pat(src,BLRectI(0,0,px_w,px_h),BL_EXTEND_MODE_PAD);
  BLMatrix2D m=BLMatrix2D::make_identity();
  m.translate(dst.x,dst.y);
  m.scale(dst.w/double(px_w),dst.h/double(px_h));
  pat.set_transform(m);
  r=p->ctx.save();if(r)return check(r);
  if(clip)r=p->ctx.clip_to_rect(BLRect(clip->x,clip->y,clip->w,clip->h));
  if(!r)r=p->ctx.set_pattern_quality(interp==0?BL_PATTERN_QUALITY_NEAREST:BL_PATTERN_QUALITY_BILINEAR);
  if(!r)r=p->ctx.fill_rect(BLRect(dst.x,dst.y,dst.w,dst.h),pat);
  BLResult restored=p->ctx.restore();return check(r?r:restored);
 }catch(...){return 1;}
}
extern "C" int fg_png(void* handle,const uint8_t** data,size_t* n){
 if(!handle)return 2;try{Image *p=static_cast<Image*>(handle);BLResult r=p->ctx.flush(BL_CONTEXT_FLUSH_SYNC);BLImageCodec codec;
  if(!r)r=codec.find_by_name("PNG");if(!r)r=p->image.write_to_data(p->png,codec);if(r)return check(r);
  *data=p->png.data();*n=p->png.size();return 0;
 }catch(...){return 1;}
}
extern "C" void fg_image_close(void* p){delete static_cast<Image*>(p);}
extern "C" void fg_memory(uint64_t* used,uint64_t* reserved){BLRuntimeResourceInfo m{};bl_runtime_query_info(BL_RUNTIME_INFO_TYPE_RESOURCE,&m);*used=m.vm_used+m.zm_used;*reserved=m.vm_reserved+m.zm_reserved;}
