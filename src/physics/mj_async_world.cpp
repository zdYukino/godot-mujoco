#include "mj_dictionary_compat.h"
#include "mj_physics_server.h"
#include "mj_assets.h"
#ifdef GMJ_ACTUATOR_PARITY
#include "../../tests/actuator_parity/bridge.h"
#endif
#include <godot_cpp/classes/project_settings.hpp>
#include <atomic>
#include <thread>
#include <cstring>
#include <cmath>

namespace godot {
thread_local bool gmj_background_worker=false;
struct MjAsyncCandidate {
 std::atomic<bool> ready{false};
 uint64_t revision=0;
 mjModel *model=nullptr; mjData *data=nullptr;
 std::string error;
 String compiled_xml;
 std::vector<std::pair<RID,int>> owners;
 std::map<std::string,std::string> aliases;std::set<std::string> reset;
 std::map<std::string,std::string> actuator_aliases;std::set<std::string> actuator_reset;
 String augmentation_prefix;
 Dictionary canonical_definition;
 std::map<uint64_t,Dictionary> definitions;
 ~MjAsyncCandidate(){if(data)mj_deleteData(data);if(model)mj_deleteModel(model);}
};
namespace {
Array numbers(const mjtNum *p,int n){Array result;for(int i=0;i<n;++i)result.push_back(p[i]);return result;}
Dictionary dynamic_snapshot(const mjModel*m,const mjData*d){
 Dictionary result,joints,actuators;if(!m||!d)return result;result["time"]=d->time;
 for(int j=0;j<m->njnt;++j){Dictionary state;int type=m->jnt_type[j],nq=type==mjJNT_FREE?7:type==mjJNT_BALL?4:1,nv=type==mjJNT_FREE?6:type==mjJNT_BALL?3:1;
  state["type"]=type;state["qpos"]=numbers(d->qpos+m->jnt_qposadr[j],nq);state["qvel"]=numbers(d->qvel+m->jnt_dofadr[j],nv);state["warmstart"]=numbers(d->qacc_warmstart+m->jnt_dofadr[j],nv);joints[String::utf8(mj_id2name(m,mjOBJ_JOINT,j))]=state;
 }
 for(int a=0;a<m->nactuator;++a){const char*name=mj_id2name(m,mjOBJ_ACTUATOR,a);if(!name)continue;int c=m->actuator_ctrladr[a],nc=m->actuator_ctrlnum[a];if(c<0||nc<0||c+nc>m->nu)continue;Dictionary state;state["type"]=m->actuator_dyntype[a];state["ctrl"]=nc==1?Variant(d->ctrl[c]):Variant(numbers(d->ctrl+c,nc));state["act"]=numbers(m->actuator_actnum[a]?d->act+m->actuator_actadr[a]:nullptr,m->actuator_actnum[a]);actuators[String::utf8(name)]=state;}
 result["joints"]=joints;result["actuators"]=actuators;return result;
}
Dictionary entity_map(const Dictionary&definition){Dictionary result;Array entities=definition.get("entities",Array());for(int i=0;i<entities.size();++i){Dictionary e=entities[i];result[e["id"]]=e;}return result;}
void migration_map(const MjImported&o,Dictionary &aliases,Dictionary &reset){
 Dictionary old=entity_map(o.committed_definition),now=entity_map(o.author_definition),affected;
 bool moved=o.has_committed_pose&&o.committed_pose!=o.pose;
 Array ids=now.keys();
 for(int i=0;i<ids.size();++i){Dictionary e=now[ids[i]];if(!old.has(ids[i]))continue;Dictionary previous=old[ids[i]],a=e.get("attrs",Dictionary()),b=previous.get("attrs",Dictionary());
  bool changed=e.get("parent_id",String())!=previous.get("parent_id",String());
  for(const char*key:{"type","axis","pos","quat"})if(a.get(key,Variant())!=b.get(key,Variant()))changed=true;
  if(changed){affected[ids[i]]=true;if(String(e.get("kind",String()))=="joint")affected[e.get("parent_id",String())]=true;}
 }
 bool more=true;while(more){more=false;for(int i=0;i<ids.size();++i){Dictionary e=now[ids[i]];if(!affected.has(ids[i])&&affected.has(e.get("parent_id",String()))){affected[ids[i]]=true;more=true;}}}
 Dictionary initial=o.author_definition.get("initial",Dictionary()),previous_initial=o.committed_definition.get("initial",Dictionary());
 for(int i=0;i<ids.size();++i){Dictionary e=now[ids[i]];if(String(e.get("kind",String()))!="joint")continue;String full=String(o.prefix.c_str())+String(e["name"]);
  if(old.has(ids[i])){Dictionary previous=old[ids[i]];aliases[full]=String(o.prefix.c_str())+String(previous["name"]);}
  if(moved||affected.has(ids[i])||initial.get(e["name"],Variant())!=previous_initial.get(old.has(ids[i])?Dictionary(old[ids[i]]).get("name",e["name"]):e["name"],Variant()))reset[full]=true;
 }
}
mjtObj member_kind(const String&kind){
 if(kind=="body")return mjOBJ_BODY;if(kind=="joint")return mjOBJ_JOINT;
 if(kind=="geom")return mjOBJ_GEOM;if(kind=="actuator")return mjOBJ_ACTUATOR;
 if(kind=="site")return mjOBJ_SITE;if(kind=="camera")return mjOBJ_CAMERA;
 if(kind=="light")return mjOBJ_LIGHT;return mjOBJ_UNKNOWN;
}
String bind_members(MjImported&o,const Dictionary&definition,const mjModel*m){
 o.members.clear();o.local_members.clear();Array entities=definition.get("entities",Array());
 for(int i=0;i<entities.size();++i){Dictionary item=entities[i];mjtObj kind=member_kind(item.get("kind",String()));if(kind==mjOBJ_UNKNOWN)continue;
  String name=item.get("name",String()),local=item.get("local_name",name);if(name.is_empty())continue;if(local.is_empty())local=name;
  if(mj_name2id(m,kind,name.utf8().get_data())<0){
   Dictionary attrs=item.get("attrs",Dictionary());
   bool visual=kind==mjOBJ_GEOM&&bool(definition.get("discard_visual",false))&&bool(item.get("runtime_optional",false))&&String(attrs.get("contype",String("1"))).to_int()==0&&String(attrs.get("conaffinity",String("1"))).to_int()==0&&attrs.get("fluidshape",String("none"))==String("none");
   if(visual)continue;
   return "Canonical source member missing from compiled world: "+name;
  }
  std::string native=name.utf8().get_data();o.members[kind][native]=local.utf8().get_data();
  for(String label:{name,local}){std::string key=label.utf8().get_data();auto found=o.local_members[kind].find(key);if(found!=o.local_members[kind].end()&&found->second!=native)return "Ambiguous canonical member alias: "+label;o.local_members[kind][key]=native;}
 }
 return {};
}
Dictionary control_definition(const Dictionary&definition){
 Dictionary result=definition.duplicate(true);Array entities=result.get("entities",Array()),physical;
 for(int i=0;i<entities.size();++i){Dictionary item=entities[i];String kind=item.get("kind",String());if(kind!="body"&&kind!="joint"&&kind!="geom"&&kind!="actuator")continue;
  Dictionary attrs=item.get("attrs",Dictionary());for(const char*field:{"rgba","material","group","user"})attrs.erase(field);item["attrs"]=attrs;physical.push_back(item);}
 result["entities"]=physical;for(const char*field:{"actuator_source","label","owner","revision"})result.erase(field);return result;
}
bool same_drive(const Dictionary&old,const Dictionary&now){
 if(old.is_empty()||now.is_empty()||old.get("tag",Variant())!=now.get("tag",Variant()))return false;
 Dictionary a=Dictionary(old.get("attrs",Dictionary())).duplicate(true),b=Dictionary(now.get("attrs",Dictionary())).duplicate(true),before=old.get("targets",Dictionary()),after=now.get("targets",Dictionary());a.erase("name");b.erase("name");
 for(auto key:before.keys())if(!String(before[key]).is_empty())a[key]=before[key];for(auto key:after.keys())if(!String(after[key]).is_empty())b[key]=after[key];return a==b;
}
void canonical_migration(const MjSpace&s,Dictionary&aliases,Dictionary&reset){
 Dictionary previous=entity_map(s.committed_canonical_definition),now=entity_map(s.canonical_definition),ja,aa,jr,ar;
 bool moved=!s.committed_canonical_definition.is_empty()&&s.canonical_definition.get("world_transform",Transform3D())!=s.committed_canonical_definition.get("world_transform",Transform3D());
 Dictionary initial=s.canonical_definition.get("initial",Dictionary()),old_initial=s.committed_canonical_definition.get("initial",Dictionary());
 Dictionary controls=s.canonical_definition.get("initial_controls",Dictionary()),old_controls=s.committed_canonical_definition.get("initial_controls",Dictionary());
 for(auto key:now.keys()){Dictionary item=now[key];String kind=item.get("kind",String());if(kind!="joint"&&kind!="actuator")continue;
  String name=item.get("name",String());Dictionary old=previous.get(key,Dictionary());Dictionary&mapping=kind=="joint"?ja:aa;Dictionary&resets=kind=="joint"?jr:ar;
  if(old.is_empty()||old.get("kind",String())!=kind){resets[name]=true;continue;}
  String old_name=old.get("name",String());mapping[name]=old_name;
  if(kind=="joint"){
   Dictionary a=item.get("attrs",Dictionary()),b=old.get("attrs",Dictionary());bool changed=moved||item.get("parent_id",Variant())!=old.get("parent_id",Variant())||item.get("coordinate_identity",Variant())!=old.get("coordinate_identity",Variant());
   for(const char*field:{"type","axis","pos","quat","euler","axisangle","xyaxes","zaxis"})if(a.get(field,Variant())!=b.get(field,Variant()))changed=true;
   if(changed||initial.get(name,Variant())!=old_initial.get(old_name,Variant()))jr[name]=true;
  }else if(!same_drive(old,item)||controls.get(name,Variant())!=old_controls.get(old_name,Variant()))ar[name]=true;
 }
 // Derived free joints share the same native state migration, but not source IDs.
 if(s.model&&s.augmentation_prefix!=s.committed_augmentation_prefix){std::string before=s.committed_augmentation_prefix.utf8().get_data(),after=s.augmentation_prefix.utf8().get_data();
  for(int j=0;j<s.model->njnt;++j){const char*name=mj_id2name(s.model,mjOBJ_JOINT,j);if(name&&std::string(name).rfind(before+"native_joint_",0)==0)ja[String::utf8((after+std::string(name).substr(before.size())).c_str())]=String::utf8(name);}}
 for(auto id:s.author_reset_bodies)jr[s.augmentation_prefix+String("native_joint_")+String::num_uint64(id)]=true;
 aliases["joints"]=ja;aliases["actuators"]=aa;reset["joints"]=jr;reset["actuators"]=ar;
}

struct MapCollisionProposal { String xml; Dictionary mesh_options; Transform3D pose; };

String parse_map_collisions(const Variant &raw_pose, const Variant &raw_collisions,
                            std::vector<MapCollisionProposal> *prepared=nullptr) {
 const String error="Invalid map collision definition or placement";
 if(raw_pose.get_type()!=Variant::TRANSFORM3D||raw_collisions.get_type()!=Variant::ARRAY)return error;
 Transform3D pose=raw_pose;
 Array collisions=raw_collisions;
 for(int i=0;i<collisions.size();++i){
  Variant raw=collisions[i];
  if(raw.get_type()!=Variant::DICTIONARY)return error;
  Dictionary entry=raw;
  if(entry.get("snapshot",Variant()).get_type()!=Variant::DICTIONARY||
     entry.get("pose",Variant()).get_type()!=Variant::TRANSFORM3D)return error;
  Dictionary snapshot=entry["snapshot"];
  Variant xml=snapshot.get("xml",Variant()),mesh=snapshot.get("mesh_options",Dictionary());
  if(xml.get_type()!=Variant::STRING||String(xml).is_empty()||mesh.get_type()!=Variant::DICTIONARY)return error;
  Transform3D placement=pose*Transform3D(entry["pose"]);
  if(!placement.is_finite()||!placement.basis.is_orthogonal()||
     !placement.basis.get_scale().is_equal_approx(Vector3(1,1,1))||
     placement.basis.determinant()<=0)return error;
  if(prepared)prepared->push_back({String(xml),Dictionary(mesh).duplicate(true),placement});
 }
 return {};
}
}
bool MjPhysicsServer3D::scene_enable_authoring(const RID&r,const String&xml){
 auto*s=space(r);if(!s||flushing)return false;char error[2048]={};auto*spec=mj_parseXMLString(xml.utf8().get_data(),nullptr,error,sizeof(error));
 if(!spec){s->last_error=String::utf8(error);return false;}
 if(mjs_firstElement(spec,mjOBJ_PLUGIN)){mj_deleteSpec(spec);s->last_error="Plugins are disabled";return false;}
 auto options=spec->option;mj_deleteSpec(spec);
 if(!std::isfinite(options.timestep)||options.timestep<.0001||options.timestep>.1){s->last_error="World timestep must be at least .0001 s";return false;}
 s->options=options;s->authoring=true;s->authored_options=true;s->paused=true;s->dirty=true;s->design_blocked=true;s->compile_status="pending";++s->design_revision;
 s->gravity_direction=mj_to_godot(Vector3(s->options.gravity[0],s->options.gravity[1],s->options.gravity[2]));s->gravity=s->gravity_direction.length();if(s->gravity>0)s->gravity_direction/=s->gravity;
 return true;
}
bool MjPhysicsServer3D::scene_pause_for_author(const RID&r,bool invalidate){auto*s=space(r);if(!s||!s->authoring)return false;s->paused=true;s->single_steps=0;s->design_blocked=true;if(invalidate)++s->design_revision;s->compile_status=invalidate?"editing":"rendering";return true;}
bool MjPhysicsServer3D::scene_reset_author_body(const RID&r,const RID&id){auto*s=space(r);auto*b=body(id);if(!s||!b||b->space!=r||!s->authoring)return false;s->author_reset_bodies.insert(id.get_id());b->linear_velocity=Vector3();b->angular_velocity=Vector3();dirty(r);return true;}
bool MjPhysicsServer3D::scene_author_views_ready(const RID&r){auto*s=space(r);if(!s||!s->authoring||s->dirty||!s->model)return false;s->design_blocked=false;s->compile_status="ready";return true;}
void MjPhysicsServer3D::scene_close_authoring(const RID&r){
 auto*s=space(r);if(!s||!s->authoring)return;s->paused=true;s->candidate.reset();
#ifdef GMJ_ACTUATOR_PARITY
 gmj_actuator_parity_revoke(*s);
#endif
 for(auto&entry:s->imported)handles.free(entry.second->rid);
 s->imported.clear();s->committed_bodies.clear();s->committed_shapes.clear();s->committed_areas.clear();s->imported_query_owners.clear();s->geom_owners.clear();s->query_sdf_fields.clear();
 s->born_state.clear();s->checkpoint.clear();s->prepared_owners.clear();
 s->canonical=false;s->canonical_definition.clear();s->committed_canonical_definition.clear();s->augmentation_prefix=String();s->committed_augmentation_prefix=String();
 auto*model=s->model;auto*data=s->data;s->model=nullptr;s->data=nullptr;s->compiled_xml=String();s->compile_status="closed";s->design_blocked=true;s->dirty=true;++s->mapping_generation;++s->state_generation;
 if(model||data)async_threads.emplace_back([model,data](){gmj_background_worker=true;if(data)mj_deleteData(data);if(model)mj_deleteModel(model);});
}
RID MjPhysicsServer3D::scene_stage_author_model(const RID&r,const RID&id,const Dictionary&definition){
 // The complete staged definition is an owned input, including nested initial
 // state, mesh options and entity attrs. Caller aliases cannot relabel a token.
 Dictionary frozen=definition.duplicate(true);
 auto*s=space(r);if(!s||!s->authoring)return {};if(s->canonical){s->last_error="Canonical groups must be staged by their owning World";return {};}String xml=frozen.get("xml",String());if(xml.is_empty()){s->last_error="Missing author XML";return {};}
 String certificate_error;Dictionary actuator_source=gmj_actuator_source(frozen.get("actuator_source",Dictionary()),xml,certificate_error);
 if(!certificate_error.is_empty()){s->last_error=certificate_error;return {};}
 Transform3D pose=frozen.get("pose",Transform3D());if(!pose.is_finite()||!pose.basis.is_orthogonal()||!pose.basis.get_scale().is_equal_approx(Vector3(1,1,1))||pose.basis.determinant()<0){s->last_error="Model placement must be a finite rigid transform";return {};}
 RID result=id;MjImported*object=nullptr;
 if(id.is_valid()){auto found=s->imported.find(id.get_id());if(found==s->imported.end()||found->second->map_slot>=0){s->last_error="Unknown author model handle";return {};}object=found->second.get();}
 else{result=handles.make_rid(0);auto value=std::make_unique<MjImported>();value->rid=result;value->whole_model=true;value->prefix="import_"+std::to_string(result.get_id())+"_";object=value.get();s->imported[result.get_id()]=std::move(value);}
 Dictionary lean;Array entities=frozen.get("entities",Array()),layout;
 for(int i=0;i<entities.size();++i){Dictionary source=entities[i],item;for(const char*key:{"id","kind","name","parent_id","attrs"})if(source.has(key))item[key]=source[key];layout.push_back(item);}
 lean["entities"]=layout;lean["initial"]=frozen.get("initial",Dictionary());lean["initial_controls"]=frozen.get("initial_controls",Dictionary());lean["revision"]=frozen.get("revision",0);lean["mesh_options"]=frozen.get("mesh_options",Dictionary());
 lean["actuator_source"]=actuator_source.duplicate(true);
 object->runtime_drives.clear();object->author_xml=xml;object->author_definition=lean;object->pose=pose;object->label=frozen.get("label",String("Model"));object->query_object_id=uint64_t(int64_t(frozen.get("owner",0)));
 dirty(r);return result;
}

String MjPhysicsServer3D::scene_validate_map_collisions(const Variant &pose, const Variant &collisions) const {
 return parse_map_collisions(pose,collisions);
}

Dictionary MjPhysicsServer3D::scene_stage_map_collisions(const RID &r, int64_t owner, const Transform3D &pose, const Array &collisions) {
 Dictionary result;
 result["success"]=false;
 result["error"]="Map collisions require an authoring World and a live owner outside physics callbacks";
 auto *s=space(r);
 if(!s||!s->authoring||flushing||owner<=0||!ObjectDB::get_instance(uint64_t(owner)))return result;

 std::vector<MapCollisionProposal> prepared;
 const String error=parse_map_collisions(pose,collisions,&prepared);
 if(!error.is_empty()){result["error"]=error;return result;}

 std::vector<MjImported*> previous(prepared.size(),nullptr);
 bool changed=false;
 for(auto &entry:s->imported){
  auto &object=*entry.second;
  if(object.map_slot<0||object.query_object_id!=uint64_t(owner))continue;
  if(size_t(object.map_slot)<previous.size())previous[object.map_slot]=&object;
  else if(!bool(object.author_definition.get("removed",false))){
   object.author_definition["removed"]=true;
   changed=true;
  }
 }
 TypedArray<RID> rids;
 for(size_t index=0;index<prepared.size();++index){
  auto *object=previous[index];
  if(!object){
   auto next=std::make_unique<MjImported>();
   next->rid=handles.make_rid(0);
   next->whole_model=true;
   next->map_slot=int(index);
   next->query_object_id=uint64_t(owner);
   next->label=String::num_int64(owner)+"_map_"+String::num_int64(int64_t(index));
   next->prefix="import_"+std::to_string(next->rid.get_id())+"_";
   object=next.get();
   s->imported[object->rid.get_id()]=std::move(next);
  }
  rids.append(object->rid);
  const auto &collision=prepared[index];
  if(object->author_xml==collision.xml&&object->pose==collision.pose&&
     Dictionary(object->author_definition.get("mesh_options",Dictionary()))==collision.mesh_options&&
     !bool(object->author_definition.get("removed",false)))continue;
  object->author_xml=collision.xml;
  object->pose=collision.pose;
  object->author_definition["mesh_options"]=collision.mesh_options;
  object->author_definition.erase("removed");
  changed=true;
 }
 if(changed)dirty(r);
 result["success"]=true;
 result["error"]="";
 result["rids"]=rids;
 return result;
}
Dictionary MjPhysicsServer3D::scene_stage_author_document(const RID&r,const Dictionary&definition){
 Dictionary result;result["success"]=false;result["error"]="Invalid canonical World definition";
 auto*s=space(r);if(!s||!s->authoring||flushing)return result;
 Dictionary frozen=definition.duplicate(true);String xml=frozen.get("xml",String()),document=frozen.get("document_id",String());
 if(frozen.get("schema",Variant()).get_type()!=Variant::INT||int(frozen["schema"])!=1||document.is_empty()||xml.is_empty()||frozen.get("entities",Variant()).get_type()!=Variant::ARRAY||frozen.get("groups",Variant()).get_type()!=Variant::ARRAY||frozen.get("world_transform",Variant()).get_type()!=Variant::TRANSFORM3D)return result;
 Array all=frozen["entities"];for(int i=0;i<all.size();++i){if(all[i].get_type()!=Variant::DICTIONARY)return result;Dictionary item=all[i];for(const char*key:{"id","kind","name"})if(item.get(key,Variant()).get_type()!=Variant::STRING)return result;if(String(item["id"]).is_empty()||item.get("attrs",Variant()).get_type()!=Variant::DICTIONARY)return result;}
 if(frozen.get("owner",Variant()).get_type()!=Variant::INT||!ObjectDB::get_instance(uint64_t(int64_t(frozen["owner"])))){result["error"]="Canonical World owner is unavailable";return result;}
 Transform3D pose=frozen.get("world_transform",Transform3D());if(!pose.is_finite()||!pose.basis.is_orthogonal()||!pose.basis.get_scale().is_equal_approx(Vector3(1,1,1))||pose.basis.determinant()<=0){result["error"]="World placement must be a finite rigid transform";return result;}
 if(!s->canonical)for(const auto&entry:s->imported)if(entry.second->map_slot<0){result["error"]="Cannot mix legacy source registrations with a canonical document";return result;}
 if(s->canonical&&!s->committed_canonical_definition.is_empty()&&s->committed_canonical_definition.get("document_id",String())!=document){result["error"]="Canonical World document identity changed";return result;}
 Array groups=frozen["groups"];Dictionary ids,owned;std::vector<Dictionary> prepared;
 Dictionary full=entity_map(frozen);if(full.size()!=Array(frozen["entities"]).size())return result;
 for(int i=0;i<groups.size();++i){if(groups[i].get_type()!=Variant::DICTIONARY)return result;Dictionary group=groups[i];String id=group.get("group_id",String());
  if(id.is_empty()||ids.has(id)||String(group.get("instance_id",String())).is_empty())return result;ids[id]=true;
  uint64_t owner=uint64_t(int64_t(group.get("owner",0)));if(!owner||!ObjectDB::get_instance(owner)){result["error"]="Canonical group owner is unavailable";return result;}
  String error;Dictionary source=gmj_actuator_source(group.get("actuator_source",Dictionary()),xml,error);if(!error.is_empty()){result["error"]=error;return result;}
  if(source.get("document_id",String())!=document||source.get("group_id",String())!=id||source.get("instance_id",String())!=group.get("instance_id",String()))return result;
  if(group.get("entities",Variant()).get_type()!=Variant::ARRAY)return result;
  Array members=group["entities"];for(int j=0;j<members.size();++j){if(members[j].get_type()!=Variant::DICTIONARY)return result;Dictionary member=members[j];for(const char*key:{"id","kind","name"})if(member.get(key,Variant()).get_type()!=Variant::STRING)return result;Variant key=member["id"];String kind=member["kind"];
   if(!full.has(key)||(Dictionary(full[key]).get("name",Variant())!=member.get("name",Variant())||Dictionary(full[key]).get("kind",Variant())!=member.get("kind",Variant())||Dictionary(full[key]).get("runtime_optional",false)!=member.get("runtime_optional",false)))return result;
   if(kind=="body"||kind=="joint"||kind=="geom"||kind=="actuator"){if(owned.has(key))return result;owned[key]=true;}}
  group["actuator_source"]=source;group["discard_visual"]=frozen.get("discard_visual",false);prepared.push_back(group);
 }
 Dictionary handles_by_group;
 auto stage=[&](Dictionary value,bool world_owner)->RID{
  String id=world_owner?String("@world"):String(value["group_id"]);MjImported*object=nullptr;
  for(auto&entry:s->imported)if(entry.second->canonical&&entry.second->group_id==id&&(world_owner||entry.second->author_definition.get("instance_id",String())==value.get("instance_id",String()))){object=entry.second.get();break;}
  if(!object){auto added=std::make_unique<MjImported>();added->rid=handles.make_rid(0);added->canonical=true;added->document_owner=world_owner;added->group_id=id;object=added.get();s->imported[added->rid.get_id()]=std::move(added);}
  object->pose=pose;replace_dictionary(object->author_definition,value.duplicate(true));return object->rid;
 };
 for(auto&entry:s->imported)if(entry.second->canonical)entry.second->author_definition["removed"]=true;
 Dictionary world;world["entities"]=frozen["entities"];world["owner"]=frozen.get("owner",0);world["label"]="World";world["pose"]=pose;world["initial"]=frozen.get("initial",Dictionary());world["initial_controls"]=frozen.get("initial_controls",Dictionary());world["discard_visual"]=frozen.get("discard_visual",false);
 RID document_handle=stage(world,true);for(auto&group:prepared)handles_by_group[group["group_id"]]=stage(group,false);
 s->canonical=true;s->canonical_definition=frozen;s->augmentation_prefix=frozen.get("augmentation_prefix",String("__godot_"));
 dirty(r);result["success"]=true;result["error"]="";result["document_handle"]=document_handle;result["group_handles"]=handles_by_group;result["design_revision"]=int64_t(s->design_revision);return result;
}
bool MjPhysicsServer3D::scene_stage_author_remove(const RID&r,const RID&id){auto*s=space(r);if(!s||!s->authoring)return false;auto it=s->imported.find(id.get_id());if(it==s->imported.end()||it->second->canonical)return false;if(!bool(it->second->author_definition.get("removed",false))){it->second->author_definition["removed"]=true;dirty(r);}return true;}
Dictionary MjPhysicsServer3D::scene_async_snapshot(const RID&r){
 Dictionary result;auto*s=space(r);if(!s||!s->authoring||!s->dirty||s->compile_status=="editing")return result;
 s->preparing_source=true;bool ok=rebuild(*s);s->preparing_source=false;
 if(!ok){result["error"]=s->last_error;return result;}
 result["op"]="world";result["base_xml"]=s->prepared_xml;result["revision"]=int64_t(s->design_revision);result["state"]=dynamic_snapshot(s->model,s->data);
 PackedByteArray options;options.resize(sizeof(mjOption));std::memcpy(options.ptrw(),&s->options,sizeof(mjOption));result["options"]=options;
 Array sources;Dictionary aliases,reset;
 if(s->canonical){
  canonical_migration(*s,aliases,reset);Dictionary overrides;
  Dictionary entities=entity_map(s->canonical_definition),previous=entity_map(s->committed_canonical_definition);
  for(auto&entry:s->imported){auto&o=*entry.second;if(!o.canonical||bool(o.author_definition.get("removed",false)))continue;
   for(auto id:o.runtime_drives.keys())if(entities.has(id)){Dictionary entity=entities[id];if(entity.get("kind",String())==String("actuator")&&same_drive(previous.get(id,Dictionary()),entity))overrides[entity["name"]]=o.runtime_drives[id];}}
  result["mode"]="canonical";result["canonical"]=s->canonical_definition;result["runtime_drives"]=overrides;
 }
 for(auto &entry:s->imported){auto&o=*entry.second;if(bool(o.author_definition.get("removed",false))||(s->canonical&&o.map_slot<0))continue;
  const std::string prefix=s->canonical?o.map_prefix(s->augmentation_prefix):o.prefix;
  Dictionary source;source["xml"]=o.author_xml.is_empty()&&o.spec?gmj_spec_xml(o.spec):o.author_xml;source["prefix"]=String(prefix.c_str());source["pose"]=o.pose;source["initial"]=o.author_definition.get("initial",Dictionary());source["initial_controls"]=o.author_definition.get("initial_controls",Dictionary());source["mesh_options"]=o.author_definition.get("mesh_options",Dictionary());source["runtime_drives"]=o.runtime_drives;source["map_collision"]=o.map_slot>=0;sources.push_back(source);
  if(!s->canonical)migration_map(o,aliases,reset);
 }
 if(!s->canonical)for(auto id:s->author_reset_bodies)reset[String("native_joint_")+String::num_uint64(id)]=true;
 result["sources"]=sources;result["aliases"]=aliases;result["reset"]=reset;s->compile_status="compiling";return result.duplicate(true);
}
bool MjPhysicsServer3D::scene_submit_async(const RID&r,int64_t revision,const Dictionary&result){
 auto*s=space(r);if(!s||!s->authoring||revision<0||uint64_t(revision)!=s->design_revision)return false;
 String path=result.get("compiled_path",String());Dictionary snapshot=result.get("snapshot",Dictionary()),state=snapshot.get("state",Dictionary());
 Array input=state.get("integration",Array());std::vector<double> integration;for(int i=0;i<input.size();++i){double value=input[i];if(!std::isfinite(value)){s->last_error="Invalid compiled integration state";return false;}integration.push_back(value);}
 auto candidate=std::make_shared<MjAsyncCandidate>();candidate->revision=revision;candidate->compiled_xml=snapshot.get("xml",String());candidate->owners=s->prepared_owners;
 candidate->augmentation_prefix=s->augmentation_prefix;replace_dictionary(candidate->canonical_definition,s->canonical_definition.duplicate(true));
 for(auto&entry:s->imported)replace_dictionary(candidate->definitions[entry.first],entry.second->author_definition.duplicate(true));
 {Dictionary aliases=result.get("aliases",Dictionary()),reset=result.get("reset",Dictionary());
  Dictionary joints=aliases.has("joints")?Dictionary(aliases["joints"]):aliases,joint_reset=reset.has("joints")?Dictionary(reset["joints"]):reset;
  Dictionary actuators=aliases.get("actuators",Dictionary()),actuator_reset=reset.get("actuators",Dictionary());
  for(auto key:joints.keys()){String k=key,v=joints[key];candidate->aliases[k.utf8().get_data()]=v.utf8().get_data();}
  for(auto key:joint_reset.keys()){String k=key;candidate->reset.insert(k.utf8().get_data());}
  for(auto key:actuators.keys()){String k=key,v=actuators[key];candidate->actuator_aliases[k.utf8().get_data()]=v.utf8().get_data();}
  for(auto key:actuator_reset.keys()){String k=key;candidate->actuator_reset.insert(k.utf8().get_data());}
 }s->candidate=candidate;s->compile_status="loading";
 std::string filename=ProjectSettings::get_singleton()->globalize_path(path).utf8().get_data();
 async_threads.emplace_back([candidate,filename,integration=std::move(integration)](){
  gmj_background_worker=true;
  candidate->model=mj_loadModel(filename.c_str(),nullptr);
  if(!candidate->model)candidate->error="Cannot load compiled world artifact";
  else if(candidate->model->nplugin)candidate->error="Compiled plugins are disabled";
  else if(integration.size()!=size_t(mj_stateSize(candidate->model,mjSTATE_INTEGRATION)))candidate->error="Compiled world state ABI mismatch";
  else{candidate->data=mj_makeData(candidate->model);if(!candidate->data)candidate->error="Cannot allocate compiled world data";
   else{mj_setState(candidate->model,candidate->data,integration.data(),mjSTATE_INTEGRATION);mj_forward(candidate->model,candidate->data);for(int i=0;i<candidate->model->nv;++i)if(!std::isfinite(candidate->data->qacc[i]))candidate->error="Nonfinite compiled world dynamics";}}
  candidate->ready.store(true,std::memory_order_release);
 });return true;
}
void MjPhysicsServer3D::scene_async_error(const RID&r,const String&error){auto*s=space(r);if(!s)return;s->last_error=error;s->compile_status="failed";s->paused=true;s->design_blocked=true;}
void MjPhysicsServer3D::process_async_worlds(){
 for(auto &entry:spaces){auto&s=*entry.second;auto candidate=s.candidate;if(!candidate||!candidate->ready.load(std::memory_order_acquire))continue;
  s.candidate.reset();if(candidate->revision!=s.design_revision)continue;
  if(!candidate->error.empty()){scene_async_error(s.rid,String::utf8(candidate->error.c_str()));continue;}
  auto*m=candidate->model;auto*d=candidate->data;
  using Members=std::map<mjtObj,std::map<std::string,std::string>>;
  std::map<uint64_t,Members> member_maps,local_maps;String binding_error;
  if(s.canonical)for(auto&entry:s.imported){Dictionary definition=candidate->definitions[entry.first];if(!entry.second->canonical||bool(definition.get("removed",false)))continue;
   MjImported check;check.canonical=true;binding_error=bind_members(check,definition,m);if(!binding_error.is_empty())break;
   member_maps[entry.first]=std::move(check.members);local_maps[entry.first]=std::move(check.local_members);
  }
  if(!binding_error.is_empty()){scene_async_error(s.rid,binding_error);continue;}
  // Control and velocity inputs remain live while paused. Take their latest
  // compatible values; qpos comes from the validated, paused design snapshot.
  if(s.model)for(int j=0;j<m->njnt;++j){const char*raw_name=mj_id2name(m,mjOBJ_JOINT,j);if(!raw_name)continue;std::string name=raw_name;auto mapped=candidate->aliases.find(name);std::string old=mapped==candidate->aliases.end()?name:mapped->second;if(candidate->reset.count(name))continue;int previous=mj_name2id(s.model,mjOBJ_JOINT,old.c_str());if(previous<0||s.model->jnt_type[previous]!=m->jnt_type[j])continue;int nv=m->jnt_type[j]==mjJNT_FREE?6:m->jnt_type[j]==mjJNT_BALL?3:1;mju_copy(d->qvel+m->jnt_dofadr[j],s.data->qvel+s.model->jnt_dofadr[previous],nv);}
  if(s.model)for(int a=0;a<m->nactuator;++a){const char*name=mj_id2name(m,mjOBJ_ACTUATOR,a);if(!name)continue;auto alias=candidate->actuator_aliases.find(name);int old=mj_name2id(s.model,mjOBJ_ACTUATOR,alias==candidate->actuator_aliases.end()?name:alias->second.c_str());bool reset_target=candidate->actuator_reset.count(name);if(m->actuator_trntype[a]==mjTRN_JOINT||m->actuator_trntype[a]==mjTRN_JOINTINPARENT){const char*target=mj_id2name(m,mjOBJ_JOINT,m->actuator_trnid[2*a]);reset_target=reset_target||(target&&candidate->reset.count(target));}
   if(old<0||reset_target||m->actuator_ctrlnum[a]!=s.model->actuator_ctrlnum[old])continue;
   int c=m->actuator_ctrladr[a],before=s.model->actuator_ctrladr[old],count=m->actuator_ctrlnum[a];if(c>=0&&before>=0&&count>=0&&c+count<=m->nu&&before+count<=s.model->nu)mju_copy(d->ctrl+c,s.data->ctrl+before,count);
  }
  std::vector<std::pair<RID,int>> mapped(m->ngeom);
  std::string augmentation=candidate->augmentation_prefix.utf8().get_data();
  for(size_t i=0;i<candidate->owners.size();++i){int g=mj_name2id(m,mjOBJ_GEOM,(augmentation+"g"+std::to_string(i)).c_str());if(g>=0)mapped[g]=candidate->owners[i];}
  std::map<int,std::unique_ptr<MjBody>> query_owners;
  // Group owners precede the document fallback; world-body geoms need no body RID.
  for(int pass=0;pass<2;++pass)for(auto&o:s.imported){auto&object=*o.second;if(object.document_owner!=(pass==1))continue;Dictionary definition=candidate->definitions[o.first];if(bool(definition.get("removed",false)))continue;
   const std::string prefix=s.canonical&&object.map_slot>=0?object.map_prefix(candidate->augmentation_prefix):object.prefix;
   int local=0;for(int g=0;g<m->ngeom;++g){const char*name=mj_id2name(m,mjOBJ_GEOM,g);bool member=object.canonical?name&&member_maps[o.first][mjOBJ_GEOM].count(name):name&&std::string(name).rfind(prefix,0)==0;
    if(!member||(object.document_owner&&mapped[g].first.is_valid()))continue;
    auto owner=std::make_unique<MjBody>();owner->rid=object.rid;owner->space=s.rid;owner->object_id=object.canonical?uint64_t(int64_t(definition.get("owner",0))):object.query_object_id;owner->layer=uint32_t(m->geom_contype[g]);owner->mj_body=m->geom_bodyid[g];owner->ray_pickable=object.query_ray_pickable;mapped[g]={owner->rid,local++};query_owners[g]=std::move(owner);}}
  // Repair checkpoint names and reset changed coordinate systems, so later Reset
  // cannot bring back a removed joint type or a pose from before the author edit.
  Dictionary current=dynamic_snapshot(m,d);
  for(Dictionary*checkpoint:{&s.born_state,&s.checkpoint})if(!checkpoint->is_empty())for(const char*section:{"joints","actuators"}){
   Dictionary before=checkpoint->get(section,Dictionary()),now=current[section],retained;
   for(auto key:now.keys()){String name=key;std::string n=name.utf8().get_data();bool actuator=std::string(section)=="actuators";auto&aliases=actuator?candidate->actuator_aliases:candidate->aliases;auto alias=aliases.find(n);String old=alias==aliases.end()?name:String::utf8(alias->second.c_str());
    bool reset=actuator?candidate->actuator_reset.count(n):candidate->reset.count(n);if(actuator){int a=mj_name2id(m,mjOBJ_ACTUATOR,n.c_str());if(a>=0&&(m->actuator_trntype[a]==mjTRN_JOINT||m->actuator_trntype[a]==mjTRN_JOINTINPARENT)){const char*target=mj_id2name(m,mjOBJ_JOINT,m->actuator_trnid[2*a]);reset=reset||(target&&candidate->reset.count(target));}}
    Dictionary previous=before.get(old,Dictionary()),value=now[name];
    if(!reset&&!previous.is_empty()&&int(previous.get("type",-1))==int(value.get("type",-2)))retained[name]=previous;else retained[name]=value;
   }(*checkpoint)[section]=retained;
  }
  s.author_reset_bodies.clear();
 auto*old_model=s.model;auto*old_data=s.data;s.model=m;s.data=d;s.compiled_xml=candidate->compiled_xml;candidate->model=nullptr;candidate->data=nullptr;
  s.geom_owners=std::move(mapped);s.imported_query_owners=std::move(query_owners);s.query_sdf_fields.clear();s.dirty=false;s.design_blocked=false;s.paused=true;s.last_error="";s.compile_status="ready";s.committed_design_revision=s.design_revision;++s.revision;
  for(auto it=s.imported.begin();it!=s.imported.end();){auto&o=*it->second;Dictionary definition=candidate->definitions[it->first];if(bool(definition.get("removed",false))){handles.free(o.rid);it=s.imported.erase(it);}else{
   Dictionary before=o.committed_definition.duplicate(true),after=definition.duplicate(true);
   if(o.canonical){replace_dictionary(before,control_definition(before));replace_dictionary(after,control_definition(after));Dictionary previous=entity_map(o.committed_definition),now=entity_map(definition);for(auto id:o.runtime_drives.keys())if(!same_drive(previous.get(id,Dictionary()),now.get(id,Dictionary())))o.runtime_drives.erase(id);o.members=std::move(member_maps[it->first]);o.local_members=std::move(local_maps[it->first]);o.query_object_id=uint64_t(int64_t(definition.get("owner",0)));o.label=definition.get("label",String("World"));}
   if(o.has_committed_pose&&(before!=after||o.committed_pose!=o.pose))++o.property_revision;
   if(s.canonical&&o.map_slot>=0)o.prefix=o.map_prefix(candidate->augmentation_prefix);
   replace_dictionary(o.committed_definition,definition.duplicate(true));o.committed_pose=o.pose;o.has_committed_pose=true;++it;}}
  if(s.canonical){replace_dictionary(s.committed_canonical_definition,candidate->canonical_definition.duplicate(true));s.committed_augmentation_prefix=candidate->augmentation_prefix;}
  refresh_actuator_bindings(s);
  s.committed_bodies.clear();s.committed_shapes.clear();s.committed_areas.clear();
  for(auto&area:areas)if(area.second->space==s.rid){s.committed_areas.emplace(area.first,*area.second);for(auto&instance:area.second->shapes){auto*sh=shape(instance.shape);if(sh)s.committed_shapes[sh->rid.get_id()]=*sh;}}
  for(auto &body_entry:bodies){auto&b=*body_entry.second;if(b.space!=s.rid)continue;b.mj_body=mj_name2id(m,mjOBJ_BODY,(augmentation+"b"+std::to_string(b.rid.get_id())).c_str());read_body(b);s.committed_bodies.emplace(body_entry.first,b);for(auto&shape_instance:b.shapes){auto*sh=shape(shape_instance.shape);if(sh){auto copy=*sh;if(copy.data.get_type()==Variant::DICTIONARY)copy.data=Dictionary(copy.data).duplicate(true);s.committed_shapes[sh->rid.get_id()]=copy;}}}
  remember_initial_state(s);
  if(old_model||old_data)async_threads.emplace_back([old_model,old_data](){gmj_background_worker=true;if(old_data)mj_deleteData(old_data);if(old_model)mj_deleteModel(old_model);});
 }
}
} // namespace godot
