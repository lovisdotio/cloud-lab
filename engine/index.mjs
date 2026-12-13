import {clouds, lighting, scene, direction, frame, rad} from './library.mjs';
import {buildForm} from './forms.mjs';
import {createGL} from './webgl.mjs';
import {createGPU} from './webgpu.mjs';
export {clouds, lighting, scene, frame, direction, orbit, defaults} from './library.mjs';
async function source(name){
  const response=await fetch(new URL(name,import.meta.url));
  if(!response.ok)throw Error('Cloud Lab could not load '+name);
  return name.endsWith('.dat')?new Uint8Array(await response.arrayBuffer()):response.text();
}

// The renderer owns its canvas context. No DOM, input events or animation loop.
export async function createCloudRenderer(canvas,{backend='webgl2'}={}){
  const device=await (backend==='webgpu'?createGPU:createGL)(canvas,source);
  let lobes,measureState;
  let formKey='',fieldKey='',lightKey='',previous='',offset,sequence=0;
  function draw(options={},camera,time=0,{quality=1,accumulate=true,history=.88}={}){
    const s=scene(options);
    const {cloud,seed,erosion,density,elevation,bearing,wind,scattering,rays,haze,exposure}=s;
    const {span,center,extinction,kind}=clouds[cloud];
    const lamp=lighting[s.lighting];
    const w=canvas.width,h=canvas.height;
    const {position,yaw,pitch,fov,roll=0}=camera??frame(cloud,w/h);
    const formID=[cloud,seed].join();
    if(formID!==formKey){
      const form=buildForm(cloud,seed);
      offset=form.offset;
      lobes=form.lobes;
      device.form(form.data);
      formKey=formID;
    }
    const sun=direction(bearing*rad,elevation*rad);
    const common={span,kind,origin:[0,center,0],offset,sun,extinction:extinction*density,erosion};
    const fieldID=[formID,erosion].join();
    if(fieldID!==fieldKey){
      device.field(common);
      fieldKey=fieldID;
    }
    const lightID=[fieldKey,elevation,bearing,density].join();
    if(lightKey!==lightID){
      device.light(common);
      lightKey=lightID;
    }
    const res=[w,h].join();
    const id=[lightID,s.lighting,position,yaw,pitch,fov,scattering,rays,haze,exposure,s.shear,s.lift,s.swirl,s.pass,s.reveal,s.slice,roll,s.assembly,res,quality].join();
    if(id!==previous||!accumulate||s.pass>=5)sequence=0;
    previous=id;
    const view={...lamp,...common,resolution:[w,h],angles:[yaw,pitch],eye:position,fov:fov*rad,
      subpixel:[(sequence*.754877666+.5)%1-.5,(sequence*.56984029+.5)%1-.5],
      sequence:(sequence*.61803398875)%1,blend:Math.min(history,sequence/(sequence+1)),
      quality,roll,flow:[s.shear,s.lift,s.swirl],diagnostic:s.pass,reveal:s.reveal,cutPlane:s.slice,
      seconds:time*wind,scattering,rays,haze:haze*lamp.mist,exposure};
    measureState={...common,cutPlane:s.slice,diagnostic:s.pass};
    const samples=s.pass>=5&&{...measureState,eye:position,angles:[yaw,pitch],fov:fov*rad,
      roll,resolution:[w,h],assembly:s.assembly,reveal:s.reveal};
    const plane=2*Math.tan(fov*rad*.5);
    const horizontal=sun[0]*Math.sin(yaw)+sun[2]*Math.cos(yaw);
    const depth=horizontal*Math.cos(pitch)+sun[1]*Math.sin(pitch);
    const x=sun[0]*Math.cos(yaw)-sun[2]*Math.sin(yaw);
    const y=sun[1]*Math.cos(pitch)-horizontal*Math.sin(pitch);
    const q=Math.max(.01,depth)*plane;
    const emitter=[.5+(x*Math.cos(roll)+y*Math.sin(roll))*h/(q*w),.5+(y*Math.cos(roll)-x*Math.sin(roll))/q];
    const edge=Math.min(emitter[0],emitter[1],1-emitter[0],1-emitter[1]);
    const energy=!(s.pass&&s.reveal>=1)&&depth>0?Math.min(1,Math.max(0,edge*8))*rays*haze*lamp.halo:0;
    const shaft=lamp.direct.map(c=>Math.sqrt(c)*energy*1.54);
    device.render(sequence,view,{resolution:[w,h],emitter,shaft,filtering:quality===0?.74:0},samples,lobes);
    sequence++;
    return canvas;
  }
  function still(options,camera,time=0,samples=8){
    for(let i=0;i<samples;i++)draw(options,camera,time,{quality:2,accumulate:i!==0,history:1});
    return canvas;
  }
  function profile(){
    if(!measureState)return null;
    const values=device.probe(measureState),result={lobes,values};
    // WebGPU maps the readback asynchronously.
    return values instanceof Promise?values.then(values=>({...result,values})):result;
  }
  return {draw,still,profile,dispose:device.dispose};
}
