import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {readFileSync,readdirSync} from 'node:fs';
import {clouds,lighting,scene,frame,direction,orbit} from '../engine/index.mjs';
import {grid,buildForm} from '../engine/forms.mjs';
import {createPilot,nearest,moved,flat} from '../engine/glide.mjs';
import {Camera,aim,flight,duration} from '../examples/camera.mjs';

const ids=Object.keys(clouds);
const lights=Object.keys(lighting);
const hash=data=>createHash('sha256').update(data).digest('hex');
const near=(a,b,tol=1e-6)=>assert.ok(Math.abs(a-b)<tol,a+' vs '+b);
test('Every family works with every lighting rig and preserves the seed',()=>{
  assert.equal(ids.length,8);
  assert.equal(lights.length,7);
  for(const cloud of ids)for(const light of lights){
    const s=scene({cloud,lighting:light,seed:4294967295});
    assert.equal(s.cloud,cloud);
    assert.equal(s.seed,4294967295);
    assert.equal(s.bearing,lighting[light].bearing);
    assert.equal(s.elevation,lighting[light].elevation);
    assert.equal(clouds[cloud].lighting,undefined);
    assert.equal(lighting[light].cloud,undefined);
  }
  assert.equal(scene({seed:0}).seed,0);
  assert.equal(scene({seed:-1}).seed,4294967295);
  assert.deepEqual(scene({cloud:'__proto__',lighting:'missing'}),scene());
});
test('Scaffolds are occupied, repeatable and different for each recipe and seed',()=>{
  const shapes=new Set();
  for(const cloud of ids){
    const {data,offset}=buildForm(cloud,18);
    assert.equal(data.length,grid.reduce((a,b)=>a*b));
    assert.ok(data.some(x=>x>150)&&data.includes(0));
    assert.deepEqual(offset,buildForm(cloud,18).offset);
    assert.equal(hash(data),hash(buildForm(cloud,18).data));
    shapes.add(hash(data));shapes.add(hash(buildForm(cloud,19).data));
  }
  assert.equal(shapes.size,16);
});
test('No interface or external packages are required by the renderer',()=>{
  const dir=new URL('../engine/',import.meta.url);
  for(const file of readdirSync(dir).filter(n=>n.endsWith('.mjs')&&n!=='noise.mjs')){
    const src=readFileSync(new URL(file,dir),'utf8');
    assert.doesNotMatch(src,/\b(document|window|localStorage|requestAnimationFrame)\b/);
    for(const [_,path] of src.matchAll(/from ['"]([^'"]+)['"]/g))assert.ok(path.startsWith('./'));
  }
});
test('Orbit and inverse screen projection agree at any aspect ratio',()=>{
  for(const aspect of [.52,1.6,2.35])for(const yaw of [-3.14,-.33,.5,2.9]){
    const cam=orbit([.2,2,-1],8.5,yaw,.13,49);
    const aimAt=aim(cam,.5,.5,aspect);
    near(aimAt.bearing,yaw*180/Math.PI,.051);
    near(aimAt.elevation,.13*180/Math.PI,.051);
    near(Math.hypot(...direction(yaw,.13)),1);
    const selected=aim(cam,.65,.31,aspect);
    const [x,y,z]=direction(selected.bearing*Math.PI/180,selected.elevation*Math.PI/180);
    const horiz=x*Math.sin(yaw)+z*Math.cos(yaw);
    const d=(horiz*Math.cos(cam.pitch)+y*Math.sin(cam.pitch))*Math.tan(cam.fov*Math.PI/360);
    near(.5+.5*(x*Math.cos(yaw)-z*Math.sin(yaw))/(aspect*d),.65,.003);
    near(.5-.5*(y*Math.cos(cam.pitch)-horiz*Math.sin(cam.pitch))/d,.31,.003);
  }
});
test('All camera routes loop without a jump and pass inside their volume',()=>{
  for(const id of ids)for(const aspect of [.52,16/9]){
    const start=frame(id,aspect);
    let closest=Infinity;
    for(let i=0;i<=duration*8;i++){
      const v=flight(id,i/8,aspect);
      assert.ok([...v.position,v.pitch,v.yaw,v.fov].every(Number.isFinite));
      closest=Math.min(closest,Math.hypot(...v.position.map((x,i)=>x-clouds[id].focus[i])));
    }
    const last=flight(id,duration-.00001,aspect);
    last.position.forEach((x,i)=>near(x,start.position[i],.001));
    near(Math.sin(last.yaw),Math.sin(start.yaw),.0001);
    assert.ok(closest<clouds[id].distance*.42,id);
  }
});
test('Guided flight hands over to independent first-person movement',()=>{
  const rig=new Camera('cumulus',16/9);
  const distance=rig.radius;
  rig.rotate(1.1,-.22);
  near(rig.radius,distance);
  rig.setMode('fly');rig.tick(12,new Set(),true);
  assert.ok(rig.guided);
  const start=rig.view.position;
  rig.tick(.12,new Set(['w','shift']),false);
  assert.notDeepEqual(start,rig.view.position);
  assert.ok(!rig.guided);
  rig.reset();near(rig.radius,distance);
});
test('Volume tile has four channels and a seamless 96-cube layout',()=>{
  const bytes=readFileSync(new URL('../engine/cells.dat',import.meta.url));
  assert.equal(bytes.length,4*96**3);
});

test('The inspector sees the primitives used to construct the volume',()=>{
  const first=buildForm('cumulus',18);
  assert.equal(first.lobes.length,225*7);
  assert.deepEqual(first.lobes,buildForm('cumulus',18).lobes);
  assert.notDeepEqual(first.lobes,buildForm('cumulus',19).lobes);
  for(let i=0;i<first.lobes.length;i+=7){
    const lobe=first.lobes.slice(i,i+7);
    assert.ok(lobe.every(Number.isFinite));
    assert.ok(lobe.slice(3).every(value=>value>0));
  }
});

test('Cloud decks repeat without a step at the edge of the tile',()=>{
  const [nx,ny,nz]=grid;
  for(const id of ['stratocumulus','sea'])for(const seed of [18,7]){
    const {data}=buildForm(id,seed);
    // Mean change between two neighbouring slices across X and across Z.
    const step=(a,b,alongX)=>{
      let sum=0;
      for(let y=0;y<ny;y++)for(let i=0;i<nx;i++)
        sum+=Math.abs(alongX?data[(i*ny+y)*nx+a]-data[(i*ny+y)*nx+b]:data[(a*ny+y)*nx+i]-data[(b*ny+y)*nx+i]);
      return sum/(nx*ny);
    };
    for(const alongX of [true,false]){
      let largest=0;
      for(let i=1;i<nx;i++)largest=Math.max(largest,step(i-1,i,alongX));
      // The edge can fall on the flank of a lobe. A real break is far larger.
      assert.ok(step(nx-1,0,alongX)<largest*1.5,id+' '+seed);
    }
  }
});

// Fly a route for a while and count how often no keyframe could be reused.
function pilotRun(cloud,camera,frames,dt){
  const pilot=createPilot(),{lobes}=buildForm(cloud,18);
  const log={whole:0,idle:0,far:0,work:0};
  for(let i=0,t=6;i<frames;i++){
    t+=dt(i);
    const now=flat(camera(t,i)),near=nearest(lobes,now),plan=pilot.step(now,t,near);
    if(!plan){log.idle++;continue;}
    if(plan.work){
      const {from,to,passes,out}=plan.work;
      assert.ok(from>=0&&to>from&&to<=passes+1e-9);
      // The last slice replaces the older picture, never the newer one.
      assert.notEqual(out,plan.pair[1]);
      log.work+=to-from;
    }
    assert.ok(plan.mixing>=0&&plan.mixing<1);
    if(i&&plan.whole)log.whole++;
    if(i>10)log.far=Math.max(log.far,Math.min(...plan.at.map(v=>moved(now,v,near).shift)));
  }
  return log;
}
const uneven=i=>[1/60,1/60,1/30,1/60,1/120,1/45][i*7%6];
test('Guided flights keep their keyframes at even and uneven frame times',()=>{
  for(const cloud of ids.filter(id=>id!=='stratocumulus'&&id!=='sea'))for(const dt of [()=>1/60,uneven]){
    const {whole,far}=pilotRun(cloud,t=>flight(cloud,t+8,16/9),3000,dt);
    assert.ok(whole<=6,cloud+' lost its keyframes '+whole+' times');
    assert.ok(far<=.02,cloud);
  }
});
test('A keyframe finished just now counts before the camera is called lost',()=>{
  // Fast enough that only the newest keyframe is within reach.
  const {whole}=pilotRun('supercell',t=>flight('supercell',t*1.5+8,16/9),1500,()=>1/60);
  assert.ok(whole<=3,'lost '+whole+' times');
});
test('A resting camera earns one finished still and then no more work',()=>{
  const view=frame('cumulus',16/9);
  const {idle,work}=pilotRun('cumulus',()=>view,300,()=>1/60);
  assert.ok(idle>200);
  assert.ok(work<60);
  // A hand that skips frames has not come to rest.
  const hand=pilotRun('cumulus',(t,i)=>orbit(clouds.cumulus.focus,9,Math.floor(i/4)*.004,.03,40),300,()=>1/60);
  assert.equal(hand.idle,0);
  assert.ok(hand.work<300);
});
test('Jumps restart the picture and turning past the back does not',()=>{
  const pilot=createPilot(),{lobes}=buildForm('cumulus',18);
  const at=yaw=>flat(orbit(clouds.cumulus.focus,9,yaw,.03,40));
  const go=(yaw,t)=>pilot.step(at(yaw),t,nearest(lobes,at(yaw)));
  assert.ok(go(3.13,0).cut);
  for(let i=1;i<60;i++)assert.ok(!go(3.13+i*.0005-(i>20?2*Math.PI:0),i/60).cut);
  assert.ok(go(1,1.1).cut);
});
