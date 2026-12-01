#include "mj_dictionary_compat.h"
#include "mj_load_trace.h"
#include "mj_physics_server.h"
#include "mj_options.h"
#include "mj_collision_options.h"
#include "../mj_editor_document.h"
#include <cmath>
#include <godot_cpp/core/object.hpp>
namespace godot {
extern thread_local bool gmj_background_worker;
namespace {
Array values(const mjtNum*p,int count){Array result;for(int i=0;i<count;++i)result.push_back(p[i]);return result;}
Dictionary initial_state(const mjModel*m,const mjData*d){gmj_load_trace::mark("load.initial_state_begin");Dictionary result,joints,controls,activation,counts;counts["geom"]=m->ngeom;counts["joint"]=m->njnt;counts["actuator"]=m->nu;counts["equality"]=m->neq;counts["tendon"]=m->ntendon;counts["sensor"]=m->nsensor;result["counts"]=counts;
 for(int j=0;j<m->njnt;++j){Dictionary state;int type=m->jnt_type[j];state["qpos"]=values(d->qpos+m->jnt_qposadr[j],type==mjJNT_FREE?7:type==mjJNT_BALL?4:1);state["qvel"]=values(d->qvel+m->jnt_dofadr[j],type==mjJNT_FREE?6:type==mjJNT_BALL?3:1);joints[String(mj_id2name(m,mjOBJ_JOINT,j))]=state;}
 for(int a=0;a<m->nu;++a){String name(mj_id2name(m,mjOBJ_ACTUATOR,a));controls[name]=d->ctrl[a];if(m->actuator_actnum[a])activation[name]=values(d->act+m->actuator_actadr[a],m->actuator_actnum[a]);}
 result["joints"]=joints;result["controls"]=controls;result["activation"]=activation;gmj_load_trace::mark("load.initial_state_end");return result;
}
}
bool MjPhysicsServer3D::scene_configure_world(const RID&r,const String&xml){
 auto*s=space(r);if(!s)return false;if(!s->paused||flushing){s->last_error="Pause outside callbacks before configuring a runtime world";return false;}
 char error[2048]={};auto*spec=mj_parseXMLString(xml.utf8().get_data(),nullptr,error,sizeof(error));
 if(!spec){s->last_error=String::utf8(error);return false;}
 if(mjs_firstElement(spec,mjOBJ_PLUGIN)){mj_deleteSpec(spec);s->last_error="Plugins are disabled";return false;}
 auto options=spec->option;mj_deleteSpec(spec);
 if(!std::isfinite(options.timestep)||options.timestep<0.0001||options.timestep>.1){s->last_error="Runtime world timestep must be .0001..0.1 s";return false;}
 if(!s->imported.empty()||s->authoring){s->last_error="Configure an ordinary world before loading instances";return false;}
 auto old=s->options;bool authored=s->authored_options;auto direction=s->gravity_direction;double gravity=s->gravity;
 s->options=options;s->authored_options=true;s->gravity_direction=mj_to_godot(Vector3(options.gravity[0],options.gravity[1],options.gravity[2]));s->gravity=s->gravity_direction.length();if(s->gravity>0)s->gravity_direction/=s->gravity;
 s->dirty=true;if(!rebuild(*s)){s->options=old;s->authored_options=authored;s->gravity_direction=direction;s->gravity=gravity;return false;}s->params[AREA_PARAM_GRAVITY]=s->gravity;s->params[AREA_PARAM_GRAVITY_VECTOR]=s->gravity_direction;s->accumulator=0;return true;
}
RID MjPhysicsServer3D::scene_load_xml(const RID&r,const String&xml,const Dictionary&initial,const Dictionary&mesh_options,const String&label,const Transform3D&pose){
 gmj_load_trace::Scope trace;
 auto*s=space(r);if(!s)return {};if(!s->paused||flushing||!s->authored_options||s->authoring){s->last_error="A configured, paused ordinary runtime world is required";return {};}
 Dictionary snapshot;snapshot["format"]=2;snapshot["xml"]=xml;snapshot["state"]=initial;snapshot["mesh_options"]=mesh_options;
 Ref<MjEditorDocument> doc;doc.instantiate();if(!doc->restore(snapshot)){s->last_error=doc->get_error();return {};}
 auto*m=doc->native_model();auto options=m->opt;gmj_inherit_collision_options(options,s->options);
 String conflict=gmj_option_conflict(s->options,options);
 if(!conflict.is_empty()){s->last_error="World/model option conflict: "+conflict;return {};}
 if(m->nuserdata||m->nmocap||m->nkey){s->last_error="Runtime composition does not support global userdata, mocap bodies or keyframes";return {};}
 Dictionary state=initial_state(m,doc->native_data());
 auto*spec=doc->take_spec();gmj_inherit_collision_options(spec->option,s->options);return scene_insert(*s,spec,label,pose,true,state);
}
Dictionary gmj_actuator_source(const Variant&raw,const String&xml,String&error){
 Dictionary result;error="";
 if(raw.get_type()!=Variant::DICTIONARY){error="Invalid actuator source certificate";return result;}
 Dictionary input=raw;if(input.is_empty())return result; // Legacy callers have no certificate.
 if(input.get("schema",Variant()).get_type()!=Variant::INT||int(input["schema"])!=1){error="Unsupported actuator source certificate schema";return result;}
 result["schema"]=1;
 for(const char*key:{"token","instance_id","document_id","group_id","author_digest","context_digest","xml_sha256"}){
  Variant value=input.get(key,Variant());
  if(value.get_type()!=Variant::STRING||(std::string(key)!="group_id"&&String(value).is_empty())){error=String("Invalid actuator source ")+key;return {};}
  result[key]=value;
 }
 if(!xml.is_empty()&&String(result["xml_sha256"])!=xml.sha256_text()){error="Actuator source certificate does not match staged XML";return {};}
 Variant raw_roster=input.get("roster",Variant());if(raw_roster.get_type()!=Variant::ARRAY){error="Invalid actuator source roster";return {};}
 Array roster=raw_roster,owned;std::set<std::string> ids;
 for(int i=0;i<roster.size();++i){
  if(roster[i].get_type()!=Variant::DICTIONARY){error="Invalid actuator source record";return {};}
  Dictionary record=roster[i],item;
  for(const char*key:{"id","name","family","target_id","target_name"}){
   Variant value=record.get(key,Variant());if(value.get_type()!=Variant::STRING){error=String("Invalid actuator record ")+key;return {};}
   item[key]=value;
  }
  String identity=item["id"];if(identity.is_empty()||!ids.insert(identity.utf8().get_data()).second){error="Duplicate or missing source actuator identity";return {};}
  owned.push_back(item);
 }
 result["roster"]=owned;return result;
}
void MjPhysicsServer3D::refresh_actuator_bindings(MjSpace&s){
 ++s.mapping_generation;++s.state_generation;
 for(auto &entry:s.imported){
  auto&o=*entry.second;o.actuator_source.clear();o.actuator_bindings.clear();o.actuator_binding_error="Committed actuator source is unavailable";
  String source_error;Dictionary source=gmj_actuator_source(o.committed_definition.get("actuator_source",Dictionary()),String(),source_error);
  if(!source_error.is_empty()){o.actuator_binding_error=source_error;continue;}
  if(!s.model||source.is_empty())continue;
  replace_dictionary(o.actuator_source,source);
  Variant raw=source["roster"];
  Array roster=raw;Dictionary mapped;String error;
  for(int i=0;i<roster.size();++i){
   if(roster[i].get_type()!=Variant::DICTIONARY){error="Invalid committed actuator entry";break;}
   Dictionary input=roster[i];String identity=input.get("id",String()),name=input.get("name",String());
   if(identity.is_empty()||mapped.has(identity)){error="Duplicate or missing source actuator identity";break;}
   Dictionary item=input.duplicate(true);item["supported"]=false;item["record_index"]=-1;item["ctrladr"]=-1;item["ctrlnum"]=0;item["outadr"]=-1;item["outnum"]=0;
   std::string native=o.resolve(mjOBJ_ACTUATOR,name);int a=native.empty()?-1:mj_name2id(s.model,mjOBJ_ACTUATOR,native.c_str());
   if(a>=0&&a<s.model->nactuator){
    int c=s.model->actuator_ctrladr[a],nc=s.model->actuator_ctrlnum[a],out=s.model->actuator_outadr[a],no=s.model->actuator_outnum[a];
    item["record_index"]=a;item["ctrladr"]=c;item["ctrlnum"]=nc;item["outadr"]=out;item["outnum"]=no;
    String family=input.get("family",String()),target=input.get("target_name",String());int joint=s.model->actuator_trnid[2*a];
    const char *joint_name=(joint>=0&&joint<s.model->njnt)?mj_id2name(s.model,mjOBJ_JOINT,joint):nullptr;
    bool scalar=nc==1&&no==1&&c>=0&&c<s.model->nu&&out>=0&&out<s.model->nout;
    bool supported=(family=="motor"||family=="position"||family=="velocity")&&s.model->actuator_trntype[a]==mjTRN_JOINT&&joint_name&&
     (s.model->jnt_type[joint]==mjJNT_HINGE||s.model->jnt_type[joint]==mjJNT_SLIDE)&&!String(input.get("target_id",String())).is_empty()&&
     std::string(joint_name)==o.resolve(mjOBJ_JOINT,target)&&scalar;
    item["supported"]=supported;
   }
   mapped[identity]=item;
  }
  if(error.is_empty()){replace_dictionary(o.actuator_bindings,mapped);o.actuator_binding_error="";}
  else o.actuator_binding_error=error;
 }
}
Dictionary MjPhysicsServer3D::scene_actuator_binding(const RID&r,const RID&id){
 Dictionary result,identity,empty;result["ready"]=false;result["identity"]=identity;result["actuators"]=empty;result["error"]="Model instance is unavailable";
 auto*s=space(r);if(!s||!s->model||!s->data||pending_free.count(id.get_id()))return result;
 auto it=s->imported.find(id.get_id());if(it==s->imported.end())return result;auto&o=*it->second;
 Dictionary source=o.actuator_source;
 identity["instance_id"]=source.get("instance_id",String());identity["document_id"]=source.get("document_id",String());identity["group_id"]=source.get("group_id",String());identity["source_token"]=source.get("token",String());
 identity["property_revision"]=int64_t(o.property_revision);identity["world_revision"]=int64_t(s->revision);identity["mapping_generation"]=int64_t(s->mapping_generation);identity["state_generation"]=int64_t(s->state_generation);identity["object_id"]=int64_t(id.get_id());identity["space_id"]=int64_t(r.get_id());
 result["identity"]=identity;result["actuators"]=o.actuator_bindings.duplicate(true);
 String error=o.actuator_binding_error;
 if(flushing)error="Native physics callback is active";
 else if(s->dirty||s->design_blocked||(s->authoring&&s->compile_status!="ready"))error="Wait for the committed physical design";
 else if(o.query_object_id){auto*owner=ObjectDB::get_instance(o.query_object_id);if(!owner||owner->is_queued_for_deletion())error="Model owner was removed";}
 {std::lock_guard<std::mutex> lock(requests_mutex);for(const auto&pending:control_commits)if(pending.object==id){error="Wait for the pending control preset";break;}}
 result["ready"]=error.is_empty();result["error"]=error;return result;
}
Dictionary MjPhysicsServer3D::scene_actuator_access(const RID&r,const RID&id,const Dictionary&request){
 Dictionary result;result["schema"]=1;
 result["request"]=request.get("request",Variant()).get_type()==Variant::INT?request["request"]:Variant(0);
 result["op"]=request.get("op",Variant()).get_type()==Variant::STRING?request["op"]:Variant(String());
 result["actuator_id"]=request.get("actuator_id",Variant()).get_type()==Variant::STRING?request["actuator_id"]:Variant(String());
 Variant raw_target=request.get("target",Variant());Dictionary target=raw_target.get_type()==Variant::DICTIONARY?Dictionary(raw_target):Dictionary();
 Dictionary echo;
 for(const char*key:{"property_revision","world_revision","mapping_generation","state_generation","object_id","space_id"})if(target.get(key,Variant()).get_type()==Variant::INT)echo[key]=target[key];
 for(const char*key:{"instance_id","document_id","group_id","source_token","key","world","instance"})if(target.get(key,Variant()).get_type()==Variant::STRING)echo[key]=target[key];
 result["target"]=echo;result["actual"]=Dictionary();result["success"]=false;result["value_valid"]=false;
 auto apply=[&]()->String{
  if(request.get("schema",Variant()).get_type()!=Variant::INT||int(request["schema"])!=1||request.get("request",Variant()).get_type()!=Variant::INT||int64_t(request["request"])<1)return "Invalid actuator request schema or identity";
  if(request.get("op",Variant()).get_type()!=Variant::STRING)return "Invalid actuator operation";
  String operation=request["op"];if(operation!="read"&&operation!="write")return "Unknown actuator operation";
  if(raw_target.get_type()!=Variant::DICTIONARY||request.get("actuator_id",Variant()).get_type()!=Variant::STRING)return "Invalid actuator target";
  Dictionary binding=scene_actuator_binding(r,id),actual=binding["identity"];
  if(!String(actual.get("source_token",String())).is_empty())result["actual"]=actual.duplicate(true);
  if(!bool(binding["ready"]))return binding["error"];
  for(const char*key:{"property_revision","world_revision","mapping_generation","state_generation","object_id","space_id"})
   if(target.get(key,Variant()).get_type()!=Variant::INT||target[key]!=actual.get(key,Variant()))return String("Stale target ")+key;
  for(const char*key:{"instance_id","document_id","group_id","source_token"})
   if(target.get(key,Variant()).get_type()!=Variant::STRING||target[key]!=actual.get(key,Variant()))return String("Stale target ")+key;
  String identity=request["actuator_id"];Dictionary roster=binding["actuators"];
  if(!roster.has(identity))return "Source actuator was removed";
  Dictionary item=roster[identity];if(!bool(item.get("supported",false)))return "This actuator is outside the supported scalar joint scope";
  // Resolve current storage inside this synchronous native call. No data/model
  // pointer or array address survives into an asynchronous message or UI view.
  auto*s=space(r);auto found=s->imported.find(id.get_id());if(found==s->imported.end())return "Model instance was removed";
  int a=item["record_index"],c=item["ctrladr"],out=item["outadr"];
  if(a<0||a>=s->model->nactuator||s->model->actuator_ctrlnum[a]!=1||s->model->actuator_outnum[a]!=1||c!=s->model->actuator_ctrladr[a]||out!=s->model->actuator_outadr[a]||c<0||c>=s->model->nu||out<0||out>=s->model->nout)return "Committed actuator address changed";
  if(!std::isfinite(s->data->ctrl[c]))return "Current control is nonfinite";
  for(int k=0;k<s->model->actuator_actnum[a];++k)if(!std::isfinite(s->data->act[s->model->actuator_actadr[a]+k]))return "Current activation is nonfinite";
  result["value_valid"]=true;result["value"]=s->data->ctrl[c];
  if(operation=="write"){
   Variant input=request.get("value",Variant());if((input.get_type()!=Variant::INT&&input.get_type()!=Variant::FLOAT)||!std::isfinite(double(input)))return "Control must be a finite number";
   double value=input;if(s->model->actuator_ctrllimited[c]&&(value<s->model->actuator_ctrlrange[2*c]||value>s->model->actuator_ctrlrange[2*c+1]))return "Control is outside the committed range";
   s->data->ctrl[c]=value;result["value"]=value;
  }
  result["ctrl_limited"]=bool(s->model->actuator_ctrllimited[c]);result["ctrl_range"]=values(s->model->actuator_ctrlrange+2*c,2);
  result["activation"]=values(s->model->actuator_actnum[a]?s->data->act+s->model->actuator_actadr[a]:nullptr,s->model->actuator_actnum[a]);
  result["success"]=true;return {};
 };result["error"]=apply();return result;
}
bool MjPhysicsServer3D::scene_set_actuator(const RID&r,const RID&id,const String&name,double value){
 {std::lock_guard<std::mutex> lock(requests_mutex);for(const auto &pending:control_commits)if(pending.object==id)return false;}
 auto*s=space(r);if(!s||!s->model||!std::isfinite(value))return false;auto it=s->imported.find(id.get_id());if(it==s->imported.end())return false;
 if(it->second->canonical&&(s->design_blocked||s->dirty))return false;std::string native=it->second->resolve(mjOBJ_ACTUATOR,name);if(native.empty())return false;
 int a=mj_name2id(s->model,mjOBJ_ACTUATOR,native.c_str());if(a<0)return false;
 if(s->model->actuator_ctrlnum[a]!=1)return false;int c=s->model->actuator_ctrladr[a];if(c<0||c>=s->model->nu||s->model->actuator_ctrllimited[c]&&(value<s->model->actuator_ctrlrange[2*c]||value>s->model->actuator_ctrlrange[2*c+1]))return false;
 s->data->ctrl[c]=value;return true;
}
bool MjPhysicsServer3D::scene_set_query_owner(const RID&r,const RID&id,uint64_t object_id,bool pickable){
 auto*s=space(r);if(!s||pending_free.count(id.get_id()))return false;
 auto it=s->imported.find(id.get_id());if(it==s->imported.end())return false;
 if(it->second->map_slot>=0&&it->second->query_object_id!=object_id)return false;
 if(object_id&&!ObjectDB::get_instance(object_id))return false;
 it->second->query_object_id=object_id;it->second->query_ray_pickable=pickable;
 for(auto&e:s->imported_query_owners)if(e.second->rid==id){e.second->object_id=object_id;e.second->ray_pickable=pickable;}
 return true;
}
bool MjPhysicsServer3D::scene_release_model(const RID&r,const RID&id){
 auto*s=space(r);if(!s)return false;
 auto found=s->imported.find(id.get_id());if(found==s->imported.end())return false;
 if(flushing){pending_free.insert(id.get_id());return true;}
 if(found->second->map_slot>=0)return scene_stage_author_remove(r,id);
 bool paused=s->paused;s->paused=true;bool ok=scene_remove(r,id);s->paused=paused;return ok;
}
int64_t MjPhysicsServer3D::scene_request_control_commit(const RID&r,const RID&id,const Dictionary&p,int64_t revision){
 std::lock_guard<std::mutex> lock(requests_mutex);
 if(control_commits.size()>=64||control_results.size()>=256||revision<0)return 0;
 for(const auto &pending:control_commits)if(pending.object==id)return 0;
 int64_t request=next_request_id++;control_commits.push_back({request,revision,r,id,p.duplicate(true)});return request;
}
bool MjPhysicsServer3D::scene_cancel_control_commit(int64_t request){
 std::lock_guard<std::mutex> lock(requests_mutex);
 for(auto it=control_commits.begin();it!=control_commits.end();++it)if(it->request==request){
  Dictionary result;result["request"]=request;result["success"]=false;result["revision"]=it->expected_revision;result["error"]="Preset cancelled before commit";result["cancelled"]=true;
  control_commits.erase(it);control_results[request]=result;return true;
 }return false;
}
void MjPhysicsServer3D::scene_discard_control_commit(int64_t request){
 std::lock_guard<std::mutex> lock(requests_mutex);
 for(auto it=control_commits.begin();it!=control_commits.end();++it)if(it->request==request){control_commits.erase(it);break;}
 control_results.erase(request);
}
Dictionary MjPhysicsServer3D::scene_control_result(int64_t request){
 std::lock_guard<std::mutex> lock(requests_mutex);
 auto result=control_results.find(request);if(result==control_results.end())return {};
 Dictionary value=result->second;control_results.erase(result);return value;
}
void MjPhysicsServer3D::process_control_commits(){
 std::deque<ControlCommit> pending;
 {std::lock_guard<std::mutex> lock(requests_mutex);pending.swap(control_commits);}
 for(const auto &request:pending){
  Dictionary result;result["request"]=request.request;result["success"]=false;result["revision"]=request.expected_revision;
  auto apply=[&]()->String {
   auto*s=space(request.space);if(!s||!s->model)return "Runtime world was removed";
   auto found=s->imported.find(request.object.get_id());if(found==s->imported.end())return "Model instance was removed";
   auto &object=*found->second;result["revision"]=int64_t(object.property_revision);
   if(object.property_revision!=uint64_t(request.expected_revision))return "Stale property revision; refresh before retrying";
   if(s->dirty||s->design_blocked)return "Wait for the current design to compile before applying a preset";
   Dictionary drives=request.snapshot.get("drives",Dictionary()),kinds=request.snapshot.get("kinds",Dictionary());
   int count=0;for(int a=0;a<s->model->nactuator;++a){const char*n=mj_id2name(s->model,mjOBJ_ACTUATOR,a);if(object.owns(mjOBJ_ACTUATOR,n))++count;}
   if(count!=drives.size()||count!=kinds.size())return "Actuator set mismatch";
   mjModel*m=mj_copyModel(nullptr,s->model);if(!m)return "Cannot allocate preset candidate model";
   mjData*d=mj_makeData(m);if(!d){mj_deleteModel(m);return "Cannot allocate preset candidate data";}mj_copyData(d,m,s->data);
   auto fail=[&](const String&e){mj_deleteData(d);mj_deleteModel(m);return e;};
   for(auto key:drives.keys()){
    String label=key;std::string native=object.resolve(mjOBJ_ACTUATOR,label);int a=native.empty()?-1:mj_name2id(m,mjOBJ_ACTUATOR,native.c_str());if(a<0||m->actuator_trntype[a]!=mjTRN_JOINT||m->actuator_ctrlnum[a]!=1||m->actuator_outnum[a]!=1)return fail("Missing supported named actuator");int c=m->actuator_ctrladr[a];if(c<0||c>=m->nu)return fail("Invalid preset control address");
    Dictionary fields=drives[key];String kind=kinds.get(key,String());auto*g=m->actuator_gainprm+a*mjNGAIN;auto*b=m->actuator_biasprm+a*mjNBIAS;
    for(auto field:fields.keys()){Variant v=fields[field];if((v.get_type()!=Variant::FLOAT&&v.get_type()!=Variant::INT)||!std::isfinite(double(v)))return fail("Invalid numeric preset field");}
    double control=fields.get("control",NAN);if(!std::isfinite(control)||(m->actuator_ctrllimited[c]&&(control<m->actuator_ctrlrange[2*c]||control>m->actuator_ctrlrange[2*c+1])))return fail("Preset control out of range");
    if(kind=="position-compatible"){
     double kp=fields.get("kp",0.),kv=fields.get("kv",-1.);if(kp<=0||kv<0||fields.size()!=3)return fail("Invalid position gains");g[0]=kp;b[1]=-kp;b[2]=-kv;
    }else if(kind=="velocity-compatible"){
     double kv=fields.get("kv",0.);if(kv<=0||fields.size()!=2)return fail("Invalid velocity gain");g[0]=kv;b[2]=-kv;
    }else if(kind!="general/non-PD"||fields.size()!=1)return fail("Invalid actuator preset kind");
    d->ctrl[c]=control;
   }
   int warnings[mjNWARNING];for(int i=0;i<mjNWARNING;++i)warnings[i]=d->warning[i].number;
   mj_forward(m,d);
   auto valid=[](const mjtNum*p,int n,bool bounded){for(int i=0;i<n;++i)if(!std::isfinite(p[i])||(bounded&&mju_isBad(p[i])))return false;return true;};
   if(!valid(d->qpos,m->nq,true)||!valid(d->qvel,m->nv,true)||!valid(d->qacc,m->nv,true)||!valid(d->qacc_smooth,m->nv,true)||!valid(d->actuator_force,m->nout,false)||!valid(d->qfrc_actuator,m->nv,false)||!valid(d->qfrc_constraint,m->nv,false))return fail("Unsafe migrated candidate dynamics; preset not committed");
   for(int i=0;i<mjNWARNING;++i)if(d->warning[i].number!=warnings[i])return fail("Candidate dynamics produced a warning; preset not committed");
   auto*old_model=s->model;auto*old_data=s->data;s->query_sdf_fields.clear();s->model=m;s->data=d;Dictionary retained=drives.duplicate(true);if(object.canonical){retained.clear();Array members=object.committed_definition.get("entities",Array());for(int i=0;i<members.size();++i){Dictionary item=members[i];if(item.get("kind",String())!=String("actuator"))continue;String name=item.get("name",String());for(auto key:drives.keys())if(object.resolve(mjOBJ_ACTUATOR,key)==std::string(name.utf8().get_data()))retained[item["id"]]=drives[key];}}replace_dictionary(object.runtime_drives,retained);++object.property_revision;++s->revision;
   refresh_actuator_bindings(*s);
   result["revision"]=int64_t(object.property_revision);result["success"]=true;result["state"]=scene_state(request.space,request.object);
   async_threads.emplace_back([old_model,old_data](){gmj_background_worker=true;mj_deleteData(old_data);mj_deleteModel(old_model);});return {};
  };result["error"]=apply();std::lock_guard<std::mutex> lock(requests_mutex);control_results[request.request]=result;
 }
}
} // namespace godot
