import {grid,shapeSize,lightSize} from './forms.mjs';
// One triangle covers the target. The instance index selects a volume slice.
const vertex=`
struct Cover{@builtin(position) position:vec4f,@location(0) @interpolate(flat) slice:u32}
@vertex fn cover(@builtin(vertex_index) i:u32,@builtin(instance_index) slice:u32)->Cover{
  return Cover(vec4f(select(-1.,3.,i==1u),select(-1.,3.,i==2u),0.,1.),slice);
}`;
const finish=vertex+`
struct Lens{resolution:vec2f,emitter:vec2f,shaft:vec3f,filtering:f32}
@group(0) @binding(1) var<uniform> lens:Lens;
@group(0) @binding(6) var image:texture_2d<f32>;
@group(0) @binding(8) var clamped:sampler;
// The image is stored top-down. Coordinates here run bottom-up, as in WebGL.
fn tap(uv:vec2f,lod:f32)->vec4f{return textureSampleLevel(image,clamped,vec2f(uv.x,1.-uv.y),lod);}
fn denoise(uv:vec2f,center:vec3f)->vec3f{
  // Range-weighted neighbours reduce the dither during single-sample motion.
  var sum=center;
  var total=1.;
  for(var y=-1;y<=1;y++){for(var x=-1;x<=1;x++){
    if(x==0&&y==0){continue;}
    let next=tap(uv+vec2f(f32(x),f32(y))/lens.resolution,0.).rgb;
    let delta=next-center;
    let w=1./(1.+dot(delta,delta)*17.);
    sum+=w*next;
    total+=w;
  }}
  return sum/total;
}
// Supplement the 3D haze integral with higher-frequency shafts at openings.
// Use actual camera transmittance, never the brightness of a sunlit surface.
fn lightShafts(uv:vec2f,noise:f32)->vec3f{
  let ray=lens.emitter-uv;
  let r=length(ray*vec2f(lens.resolution.x/lens.resolution.y,1.));
  if(lens.shaft.r<=0.||r>.96){return vec3f(0.);}
  let stop=min(.99,.41/max(r,.001));
  var flux=0.;
  let lod=clamp(log2(lens.resolution.y*.0018),0.,3.);
  for(var i=0;i<22;i++){
    let t=(f32(i)+noise)/22.;
    let p=uv+ray*(t*stop);
    let aperture=tap(p,lod).a;
    let base=tap(p,lod+4.).a;
    flux+=max(0.,aperture-.83*base)*(.4+t);
  }
  return lens.shaft*(flux/22.)*exp(-4.6*r)*(1.-smoothstep(.68,.96,r));
}
@fragment fn main(@builtin(position) position:vec4f)->@location(0) vec4f{
  let fragCoord=vec2f(position.x,lens.resolution.y-position.y);
  let uv=fragCoord/lens.resolution;
  var color=tap(uv,0.).rgb;
  let soft=tap(uv,1.35).rgb;
  let bloom=tap(uv,3.).rgb*.64+tap(uv,5.).rgb*.36;
  let grain=fract(52.982*fract(dot(fragCoord.yx,vec2f(.06711056,.00583715))))-.5;
  let glow=max(bloom-.57,vec3f(0.))*.21;
  if(lens.filtering>0.){color=mix(color,denoise(uv,color),lens.filtering);}
  let beams=lightShafts(uv,grain+.5);
  return vec4f(color+.33*(1.-lens.filtering)*(color-soft)+(glow+beams)*(1.-color)+grain*.009,1.);
}`;
// WebGPU has no generateMipmap. Each texel of a level filters the eight
// texels (four in 2D) of the level above it.
const reduce={
  '2d':vertex+`
@group(0) @binding(6) var image:texture_2d<f32>;
@group(0) @binding(8) var clamped:sampler;
@fragment fn main(@builtin(position) position:vec4f)->@location(0) vec4f{
  let size=vec2f(max(vec2u(1u),textureDimensions(image)/2u));
  return textureSampleLevel(image,clamped,position.xy/size,0.);
}`,
  '3d':vertex+`
@group(0) @binding(6) var image:texture_3d<f32>;
@group(0) @binding(8) var clamped:sampler;
@fragment fn main(@builtin(position) position:vec4f,@location(0) @interpolate(flat) slice:u32)->@location(0) vec4f{
  let size=vec3f(max(vec3u(1u),textureDimensions(image)/2u));
  return textureSampleLevel(image,clamped,vec3f(position.xy,f32(slice)+.5)/size,0.);
}`};
// The construction views read the same lobe buffer and textures as the ray marcher.
// WebGPU points are one pixel wide, so each one is drawn as a quad.
const samples=`
struct Points{eye:vec3f,angles:vec2f,resolution:vec2f,fov:f32,roll:f32,assembly:f32,cutPlane:f32,diagnostic_:i32,reveal:f32}
@group(0) @binding(1) var<uniform> view:Points;
@group(0) @binding(10) var<storage,read> lobes:array<f32>;
struct Spot{@builtin(position) position:vec4f,@location(0) ink:vec4f,@location(1) corner:vec2f}
const PI=3.14159265;
@vertex fn point(@builtin(vertex_index) vertexID:u32,@builtin(instance_index) instanceID:u32)->Spot{
  var quad=array(vec2f(-1.,-1.),vec2f(1.,-1.),vec2f(-1.,1.),vec2f(-1.,1.),vec2f(1.,-1.),vec2f(1.,1.));
  let f=vec3f(sin(view.angles.x),0.,cos(view.angles.x));
  let right=vec3f(f.z,0.,-f.x);
  let up=UP*cos(view.angles.y)-f*sin(view.angles.y);
  let front=f*cos(view.angles.y)+UP*sin(view.angles.y);
  var p:vec3f;
  var size=1.;
  var ink:vec4f;
  let cold=vec3f(.23,.72,1.);
  let hot=vec3f(1.,.39,.108);
  if(view.diagnostic_==5){
    // Each lobe is one actual ellipsoid, drawn as a family of 14 rings of 160 points.
    let id=instanceID%2240u;
    let j=instanceID/2240u;
    let centre=vec3f(lobes[7u*j],lobes[7u*j+1u],lobes[7u*j+2u]);
    let radii=vec3f(lobes[7u*j+3u],lobes[7u*j+4u],lobes[7u*j+5u]);
    let band=f32(id/160u);
    let phi=2.*PI*f32(id%160u)/160.;
    let u=select((band-8.)/6.,0.,band<3.);
    let r=sqrt(1.-u*u);
    var a=vec3f(r*cos(phi),u,r*sin(phi));
    if(band<1.){a=a.xzy;}else if(band<2.){a=a.yxz;}
    let lag=fract(f32(j)*.61803399);
    let growth=smoothstep(.68*lag,.68*lag+.32,view.assembly);
    p=centre+(centre-cloud.origin)*(.46*(1.-view.assembly))+a*radii*growth;
    let facing=max(0.,dot(normalize(view.eye-centre),a));
    let outline=pow(1.-abs(dot(normalize(view.eye-centre),a)),4.);
    var col=mix(cold,vec3f(.89,.97,1.),facing);
    if(growth<.998||f32(j)%13.<1.){col=mix(hot,vec3f(1.,.9,.64),facing*.6);}
    var k=select(.31,.78,band<3.);
    if(band==8.){k=0.;}
    size=2.43;
    ink=vec4f(col,growth*k*(.13+.66*facing+.35*outline)*smoothstep(.055,.31,max(radii.x,radii.y)));
    if(id==0u){p=centre+(centre-cloud.origin)*(.46*(1.-view.assembly));size=4.8;ink=vec4f(1.,.64,.23,growth*.96);}
  }else{
    let dim=textureDimensions(field,0);
    let index=vec3u(instanceID%dim.x,(instanceID/dim.x)%dim.y,instanceID/(dim.x*dim.y));
    let uv=(vec3f(index)+.5)/vec3f(dim);
    let voxel=textureLoad(field,index,0).rg;
    let d=voxel.r-.5;
    if(d< -.078||uv.z+0.003<view.cutPlane){
      return Spot(vec4f(2.,2.,2.,1.),vec4f(0.),vec2f(0.));
    }
    let l=textureSampleLevel(lighting,volume,uv,0.);
    let shell=exp(-22.*abs(d));
    let edge=exp(-abs(uv.z-view.cutPlane)*78.);
    let base=mix(cold,vec3f(.95,.99,1.),l.g*.6+l.r*.36);
    p=world(uv);
    let fall=exp(-abs(uv.z-.39)*3.);
    size=3.5+1.75*edge+1.64*shell;
    let c=mix(base,hot+vec3f(.14,.08,0.),clamp(edge*2.+.16*l.b,0.,1.));
    ink=vec4f(c,fall*(.15*voxel.g+.61*shell+.35*l.g*shell)+.73*edge);
  }
  let delta=p-view.eye;
  let z=dot(delta,front);
  var xy=vec2f(dot(delta,right),dot(delta,up));
  xy=mat2x2f(cos(view.roll),-sin(view.roll),sin(view.roll),cos(view.roll))*xy;
  let pixels=max(1.1,size*(view.resolution.y/935.)*clamp(cloud.span.x/max(.001,z),.68,1.7));
  let corner=quad[vertexID];
  let clip=xy*vec2f(view.resolution.y/view.resolution.x,1.)/tan(view.fov*.5)+corner*pixels/view.resolution*z;
  return Spot(vec4f(clip,0.,z),ink,corner);
}
@fragment fn spot(@builtin(position) position:vec4f,@location(0) ink:vec4f,@location(1) corner:vec2f)->@location(0) vec4f{
  if(position.x>=view.reveal*view.resolution.x){discard;}
  let d=corner*.5;
  return vec4f(ink.rgb,ink.a*exp(-16.*dot(d,d)));
}`;
// Read back one 256-pixel transect. The horizontal graph samples along +X
// through the section. For transport the probe follows the light axis.
const probe=`
struct Probe{cutPlane:f32,diagnostic_:i32}
@group(0) @binding(1) var<uniform> probe:Probe;
@fragment fn main(@builtin(position) position:vec4f)->@location(0) vec4f{
  let u=position.x/256.;
  var uv=vec3f(u,.5,select(probe.cutPlane,.5,probe.cutPlane==0.));
  if(probe.diagnostic_==1){uv=vec3f(u,probe.cutPlane,.5);}
  if(probe.diagnostic_==3||probe.diagnostic_==4||probe.diagnostic_==0){
    let sun=cloud.sun/cloud.span;
    let len=1./max(max(abs(sun.x),abs(sun.y)),abs(sun.z));
    uv=.5+sun*(.5-u)*len;
  }
  let light=textureSampleLevel(lighting,volume,uv,0.);
  let f=textureSampleLevel(field,volume,uv,0.).rg;
  let tau=(1./max(.015,light.r)-1.)/.24;
  return vec4f(textureSampleLevel(form,clamped,uv,0.).r,f.g,exp(-tau),light.b);
}`;
// WGSL aligns vec3f to 16 bytes and scalars to 4. Fields pack in declaration order.
// A field named after a reserved WGSL word ends in an underscore.
const types={f32:[4,4],i32:[4,4],vec2f:[8,8],vec3f:[12,16],vec4f:[16,16]};
function layout(code,struct){
  const body=code.replace(/\/\/.*/g,'').match(new RegExp('struct '+struct+'\\s*{([^}]*)}'))[1];
  let end=0;
  const fields=[...body.matchAll(/(\w+)\s*:\s*(\w+)/g)].map(([,key,type])=>{
    const [bytes,align]=types[type];
    const at=Math.ceil(end/align)*align;
    end=at+bytes;
    return {key,type,at:at/4};
  });
  return {fields,bytes:Math.ceil(end/16)*16};
}

// The WebGPU device owns its canvas context. No DOM, input events or animation loop.
export async function createGPU(canvas,source){
  const adapter=await navigator.gpu?.requestAdapter({powerPreference:'high-performance'});
  const context=canvas.getContext('webgpu');
  if(!adapter||!context)throw Error('Cloud Lab needs WebGPU. Enable graphics acceleration and reload.');
  const device=await adapter.requestDevice();
  const format=navigator.gpu.getPreferredCanvasFormat();
  context.configure({device,format,alphaMode:'opaque'});
  const [shared,bake,trace,cells]=await Promise.all(['volume.wgsl','bake.wgsl','trace.wgsl','cells.dat'].map(source));
  // Uniform structs are packed from the values by name, like WebGL uniforms.
  // Textures and samplers are bound by name. Each pipeline takes exactly those it reads.
  async function program(code,name,{vs='cover',fs='main',targets=[format],blend}={}){
    const module=device.createShaderModule({code,label:name});
    const {messages}=await module.getCompilationInfo();
    const errors=messages.filter(m=>m.type==='error').map(m=>m.lineNum+':'+m.linePos+' '+m.message);
    if(errors.length)throw Error(name+' shader '+errors.join('\n'));
    const pipeline=await device.createRenderPipelineAsync({label:name,layout:'auto',
      vertex:{module,entryPoint:vs},
      fragment:{module,entryPoint:fs,targets:targets.map(format=>({format,blend}))}
    }).catch(error=>{throw Error(name+' '+error.message)});
    const slots={};
    for(const [,binding,key] of code.matchAll(/@binding\((\d+)\)\s*var(?:<[^>]*>)?\s+(\w+)/g))slots[key]=+binding;
    const uniforms=[...code.matchAll(/@binding\((\d+)\)\s*var<uniform>\s*\w+\s*:\s*(\w+)/g)].map(([,binding,struct])=>{
      const {fields,bytes}=layout(code,struct);
      const buffer=device.createBuffer({size:bytes,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST});
      return {binding:+binding,fields,buffer,data:new ArrayBuffer(bytes)};
    });
    return (values,resources)=>{
      const entries=Object.entries(resources).map(([key,resource])=>({binding:slots[key],resource}));
      for(const {binding,fields,buffer,data} of uniforms){
        const floats=new Float32Array(data),ints=new Int32Array(data);
        for(const {key,type,at} of fields){
          const value=values[key.replace(/_$/,'')];
          if(value===undefined)throw Error('Missing uniform '+key);
          if(type==='i32')ints[at]=value;
          else floats.set([value].flat(),at);
        }
        device.queue.writeBuffer(buffer,0,data);
        entries.push({binding,resource:{buffer}});
      }
      const group=device.createBindGroup({layout:pipeline.getBindGroupLayout(0),entries});
      return pass=>{
        pass.setPipeline(pipeline);
        pass.setBindGroup(0,group);
      };
    };
  }
  const levels=[['3d','rg8unorm'],['3d','rgba8unorm'],['2d','rgba8unorm']];
  const additive={color:{srcFactor:'src-alpha',dstFactor:'one'},alpha:{srcFactor:'src-alpha',dstFactor:'one'}};
  const [prepare,illuminate,integrate,finishFrame,points,measure,...reducers]=await Promise.all([
    program(vertex+shared+bake,'Structure',{fs:'structureLayers',targets:Array(4).fill('rg8unorm')}),
    program(vertex+shared+bake,'Sunlight',{fs:'sunlightLayers',targets:Array(4).fill('rgba8unorm')}),
    program(vertex+shared+trace,'Cloud',{targets:['rgba8unorm']}),
    program(finish,'Lens'),
    program(shared+samples,'Samples',{vs:'point',fs:'spot',targets:['rgba8unorm'],blend:additive}),
    program(vertex+shared+probe,'Field probe',{targets:['rgba8unorm']}),
    ...levels.map(([dimension,target])=>program(reduce[dimension],'Mipmap',{targets:[target]}))
  ]);
  const mipmaps=Object.fromEntries(levels.map(([dimension,target],i)=>[dimension+target,reducers[i]]));

  const usage=GPUTextureUsage.TEXTURE_BINDING|GPUTextureUsage.RENDER_ATTACHMENT|GPUTextureUsage.COPY_DST|GPUTextureUsage.COPY_SRC;
  function texture(size,format,mips,dimension='3d'){
    return device.createTexture({size,format,dimension,usage,
      mipLevelCount:mips?1+Math.floor(Math.log2(Math.max(...size))):1});
  }
  function sampler(addressModeU,addressModeV=addressModeU){
    return device.createSampler({addressModeU,addressModeV,addressModeW:addressModeU,
      magFilter:'linear',minFilter:'linear',mipmapFilter:'linear'});
  }
  const tiled=sampler('repeat'),clamped=sampler('clamp-to-edge'),mirrored=sampler('mirror-repeat','clamp-to-edge');
  let volume=clamped;
  const noise=texture([96,96,96],'rgba8unorm',false);
  device.queue.writeTexture({texture:noise},cells,{bytesPerRow:96*4,rowsPerImage:96},[96,96,96]);
  const scaffold=texture(grid,'r8unorm',false);
  const field=texture(shapeSize,'rg8unorm',true),light=texture(lightSize,'rgba8unorm',true);
  const views={cells:noise.createView(),form:scaffold.createView(),field:field.createView(),lighting:light.createView()};
  const transect=texture([256,1],'rgba8unorm',false,'2d');
  function target(view,depthSlice){
    return {view,depthSlice,loadOp:'clear',storeOp:'store'};
  }
  function mipmap(encoder,tex){
    const use=mipmaps[tex.dimension+tex.format];
    for(let level=1;level<tex.mipLevelCount;level++){
      const bind=use({},{image:tex.createView({baseMipLevel:level-1,mipLevelCount:1}),clamped});
      const view=tex.createView({baseMipLevel:level,mipLevelCount:1});
      const depth=tex.dimension==='3d'?Math.max(1,tex.depthOrArrayLayers>>level):0;
      for(let z=0;z<Math.max(1,depth);z++){
        const pass=encoder.beginRenderPass({colorAttachments:[target(view,depth?z:undefined)]});
        bind(pass);
        pass.draw(3,1,0,z);
        pass.end();
      }
    }
  }
  function bakeVolume(tex,bind){
    const encoder=device.createCommandEncoder();
    const view=tex.createView({mipLevelCount:1});
    for(let z=0;z<tex.depthOrArrayLayers;z+=4){
      const pass=encoder.beginRenderPass({colorAttachments:[0,1,2,3].map(a=>target(view,z+a))});
      bind(pass);
      pass.draw(3,1,0,z);
      pass.end();
    }
    mipmap(encoder,tex);
    device.queue.submit([encoder.finish()]);
  }

  let targets=[],size='',shape,lobeBuffer;
  return {
    form(data){
      device.queue.writeTexture({texture:scaffold},data,{bytesPerRow:grid[0],rowsPerImage:grid[1]},grid);
    },
    field(common){
      volume=(common.kind===5||common.kind===7)?mirrored:clamped;
      const texel=shapeSize.map(x=>1/x);
      bakeVolume(field,prepare({...common,texel},{cells:views.cells,form:views.form,tiled,clamped}));
    },
    light(common){
      const texel=lightSize.map(x=>1/x);
      bakeVolume(light,illuminate({...common,texel},{field:views.field,volume}));
    },
    render(sequence,view,lens,samples,lobes){
      const [w,h]=view.resolution,res=[w,h].join();
      // An empty canvas has no texture to draw into. WebGL draws nothing here too.
      if(!w||!h)return;
      if(res!==size){
        for(const tex of targets)tex.destroy();
        targets=[0,1].map(()=>texture([w,h],'rgba8unorm',true,'2d'));
        size=res;
      }
      const write=targets[sequence%2],read=targets[1-sequence%2];
      const encoder=device.createCommandEncoder();
      const pass=encoder.beginRenderPass({colorAttachments:[target(write.createView({mipLevelCount:1}))]});
      integrate(view,{...views,history:read.createView(),tiled,clamped,volume})(pass);
      pass.draw(3);
      if(samples){
        if(lobes!==shape){
          lobeBuffer?.destroy();
          lobeBuffer=device.createBuffer({size:lobes.byteLength,usage:GPUBufferUsage.STORAGE|GPUBufferUsage.COPY_DST});
          device.queue.writeBuffer(lobeBuffer,0,lobes);
          shape=lobes;
        }
        points(samples,{lobes:{buffer:lobeBuffer},field:views.field,lighting:views.lighting,volume})(pass);
        pass.draw(6,samples.diagnostic===5?14*160*lobes.length/7:shapeSize.reduce((a,b)=>a*b));
      }
      pass.end();
      mipmap(encoder,write);
      const screen=encoder.beginRenderPass({colorAttachments:[target(context.getCurrentTexture().createView())]});
      finishFrame(lens,{image:write.createView(),clamped})(screen);
      screen.draw(3);
      screen.end();
      device.queue.submit([encoder.finish()]);
    },
    async probe(state){
      const encoder=device.createCommandEncoder();
      const pass=encoder.beginRenderPass({colorAttachments:[target(transect.createView())]});
      measure(state,{form:views.form,field:views.field,lighting:views.lighting,clamped,volume})(pass);
      pass.draw(3);
      pass.end();
      const buffer=device.createBuffer({size:4*256,usage:GPUBufferUsage.MAP_READ|GPUBufferUsage.COPY_DST});
      encoder.copyTextureToBuffer({texture:transect},{buffer,bytesPerRow:4*256},[256,1]);
      device.queue.submit([encoder.finish()]);
      await buffer.mapAsync(GPUMapMode.READ);
      const values=new Uint8Array(buffer.getMappedRange()).slice();
      buffer.destroy();
      return values;
    },
    dispose(){
      context.unconfigure();
      device.destroy();
    }
  };
}
