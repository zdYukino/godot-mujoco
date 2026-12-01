#include "mj_collision_stats.h"
#include "mj_load_trace.h"
#include "mj_g1_import.h"
#include "mj_options.h"
#include "mj_physics_server.h"
#include <godot_cpp/classes/project_settings.hpp>
#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <algorithm>
#include <cmath>
#include <sstream>
#include <iomanip>

namespace godot {
namespace {
bool belongs(const char *name,const std::string &prefix){return name && std::string(name).rfind(prefix,0)==0;}
bool rigid_pose(const Transform3D &t){return t.is_finite() && t.basis.is_orthogonal() && t.basis.get_scale().is_equal_approx(Vector3(1,1,1)) && t.basis.determinant()>0;}
Transform3D geom_pose(const mjData *d,int g){const auto *p=d->geom_xpos+3*g,*m=d->geom_xmat+9*g;Basis b;for(int r=0;r<3;++r)for(int c=0;c<3;++c)b[r][c]=m[3*r+c];return Transform3D(mj_to_godot(b),mj_to_godot(Vector3(p[0],p[1],p[2])));}
}
void MjPhysicsServer3D::_bind_methods(){
 ClassDB::bind_method(D_METHOD("scene_enable_authoring","space","xml"),&MjPhysicsServer3D::scene_enable_authoring);
 ClassDB::bind_method(D_METHOD("scene_pause_for_author","space","invalidate"),&MjPhysicsServer3D::scene_pause_for_author,DEFVAL(true));
 ClassDB::bind_method(D_METHOD("scene_reset_author_body","space","body"),&MjPhysicsServer3D::scene_reset_author_body);
 ClassDB::bind_method(D_METHOD("scene_author_views_ready","space"),&MjPhysicsServer3D::scene_author_views_ready);
 ClassDB::bind_method(D_METHOD("scene_close_authoring","space"),&MjPhysicsServer3D::scene_close_authoring);
 ClassDB::bind_method(D_METHOD("scene_stage_author_model","space","object","definition"),&MjPhysicsServer3D::scene_stage_author_model);
 ClassDB::bind_method(D_METHOD("scene_validate_map_collisions","pose","collisions"),&MjPhysicsServer3D::scene_validate_map_collisions);
 ClassDB::bind_method(D_METHOD("scene_stage_map_collisions","space","owner","pose","collisions"),&MjPhysicsServer3D::scene_stage_map_collisions);
 ClassDB::bind_method(D_METHOD("scene_stage_author_document","space","definition"),&MjPhysicsServer3D::scene_stage_author_document);
 ClassDB::bind_method(D_METHOD("scene_stage_author_remove","space","object"),&MjPhysicsServer3D::scene_stage_author_remove);
 ClassDB::bind_method(D_METHOD("scene_async_snapshot","space"),&MjPhysicsServer3D::scene_async_snapshot);
 ClassDB::bind_method(D_METHOD("scene_submit_async","space","revision","result"),&MjPhysicsServer3D::scene_submit_async);
 ClassDB::bind_method(D_METHOD("scene_async_error","space","error"),&MjPhysicsServer3D::scene_async_error);
 ClassDB::bind_method(D_METHOD("scene_request_heightfield","space","body","design","owner","revision"),&MjPhysicsServer3D::scene_request_heightfield);
 ClassDB::bind_method(D_METHOD("scene_heightfield_result","request"),&MjPhysicsServer3D::scene_heightfield_result);
 ClassDB::bind_method(D_METHOD("scene_cancel_heightfield","request"),&MjPhysicsServer3D::scene_cancel_heightfield);
 ClassDB::bind_method(D_METHOD("scene_request_world_command","space","command","count"),&MjPhysicsServer3D::scene_request_world_command,DEFVAL(1));
 ClassDB::bind_method(D_METHOD("scene_world_command_result","request"),&MjPhysicsServer3D::scene_world_command_result);
 ClassDB::bind_method(D_METHOD("scene_cancel_world_command","request"),&MjPhysicsServer3D::scene_cancel_world_command);
 ClassDB::bind_method(D_METHOD("scene_discard_control_commit","request"),&MjPhysicsServer3D::scene_discard_control_commit);
 ClassDB::bind_method(D_METHOD("scene_request_control_commit","space","object","preset","revision"),&MjPhysicsServer3D::scene_request_control_commit);
 ClassDB::bind_method(D_METHOD("scene_cancel_control_commit","request"),&MjPhysicsServer3D::scene_cancel_control_commit);
 ClassDB::bind_method(D_METHOD("scene_control_result","request"),&MjPhysicsServer3D::scene_control_result);
 ClassDB::bind_method(D_METHOD("scene_configure_world","space","xml"),&MjPhysicsServer3D::scene_configure_world);
 ClassDB::bind_method(D_METHOD("scene_set_query_owner","space","object","object_id","ray_pickable"),&MjPhysicsServer3D::scene_set_query_owner);
 ClassDB::bind_method(D_METHOD("scene_load_xml","space","xml","state","mesh_options","label","pose"),&MjPhysicsServer3D::scene_load_xml);
 ClassDB::bind_method(D_METHOD("scene_set_actuator","space","object","name","value"),&MjPhysicsServer3D::scene_set_actuator);
 ClassDB::bind_method(D_METHOD("scene_actuator_binding","space","object"),&MjPhysicsServer3D::scene_actuator_binding);
 ClassDB::bind_method(D_METHOD("scene_actuator_access","space","object","request"),&MjPhysicsServer3D::scene_actuator_access);
 ClassDB::bind_method(D_METHOD("scene_release_model","space","object"),&MjPhysicsServer3D::scene_release_model);
 ClassDB::bind_method(D_METHOD("scene_pause","space","paused"),&MjPhysicsServer3D::scene_pause);
 ClassDB::bind_method(D_METHOD("scene_import_g1","space","path","label","pose"),&MjPhysicsServer3D::scene_import_g1);
 ClassDB::bind_method(D_METHOD("scene_add_box","space","label","pose","size","mass"),&MjPhysicsServer3D::scene_add_box);
 ClassDB::bind_method(D_METHOD("scene_remove","space","object"),&MjPhysicsServer3D::scene_remove);
 ClassDB::bind_method(D_METHOD("scene_info","space"),&MjPhysicsServer3D::scene_info);
 ClassDB::bind_method(D_METHOD("scene_viewer_request","space","revision","frame","sequence","command"),&MjPhysicsServer3D::scene_viewer_request);
 ClassDB::bind_method(D_METHOD("scene_viewer_frame","space","known_revision","options"),&MjPhysicsServer3D::scene_viewer_frame);
 ClassDB::bind_method(D_METHOD("scene_viewer_ack","space","revision","frame"),&MjPhysicsServer3D::scene_viewer_ack);
 ClassDB::bind_method(D_METHOD("scene_viewer_result","request"),&MjPhysicsServer3D::scene_world_command_result);
#ifdef GMJ_NATIVE_VIEW_EXPERIMENTAL
 ClassDB::bind_method(D_METHOD("scene_native_view_snapshot","space","known_revision","include_model","viewer_options"),&MjPhysicsServer3D::scene_native_view_snapshot,DEFVAL(true),DEFVAL(Dictionary()));
#endif
 ClassDB::bind_method(D_METHOD("scene_collision_stats","space"),&MjPhysicsServer3D::scene_collision_stats);
#ifdef GMJ_VIEWER_BENCHMARK
 ClassDB::bind_method(D_METHOD("scene_benchmark","space","action","payload"),&MjPhysicsServer3D::scene_benchmark);
#endif
 ClassDB::bind_method(D_METHOD("scene_state","space","object"),&MjPhysicsServer3D::scene_state);
 ClassDB::bind_method(D_METHOD("scene_geometry","space","object"),&MjPhysicsServer3D::scene_geometry);
 ClassDB::bind_method(D_METHOD("scene_set_control","space","object","joint","target"),&MjPhysicsServer3D::scene_set_control);
#ifdef GMJ_ACTUATOR_PARITY
 ClassDB::bind_method(D_METHOD("scene_test_actuator_parity","space","action","payload"),&MjPhysicsServer3D::scene_test_actuator_parity);
#endif
}
bool MjPhysicsServer3D::scene_pause(const RID &r,bool value){auto*s=space(r);if(!s||flushing)return false;if(s->authoring){if(!value&&(s->dirty||s->design_blocked||!s->model))return false;s->paused=value;return true;}if(!rebuild(*s))return false;if(s->paused!=value)s->accumulator=0;s->paused=value;return true;}
RID MjPhysicsServer3D::scene_insert(MjSpace &s,mjSpec *spec,const String &label,const Transform3D &pose,bool whole_model,const Dictionary &initial){
 if(s.canonical){mj_deleteSpec(spec);s.last_error="Canonical Worlds accept source changes through their document stage";return {};}
 gmj_load_trace::mark("insert.enter",s.imported.size());
 std::unique_ptr<MjImported> object=std::make_unique<MjImported>();object->spec=spec;object->whole_model=whole_model;object->initial=initial;
 if(s.authored_options&&!whole_model){s.last_error="Configured worlds require portable model instances; use ordinary Godot bodies for obstacles";return {};}
 if(!s.paused||flushing){s.last_error="Pause the space outside physics callbacks before editing";return {};}
 if(!rigid_pose(pose)||label.is_empty()){s.last_error="A nonempty unique label and finite rigid pose are required";return {};}
 for(auto &e:s.imported)if(e.second->label==label){s.last_error="Duplicate object label";return {};}
 int serial=0;if(!whole_model)for(auto*e=mjs_firstElement(spec,mjOBJ_GEOM);e;e=mjs_nextElement(spec,e))mjs_setName(e,("geom_"+std::to_string(serial++)).c_str());
 RID id=handles.make_rid(0);object->rid=id;object->label=label;object->pose=pose;object->prefix="import_"+std::to_string(id.get_id())+"_";
 bool was_dirty=s.dirty;s.imported[id.get_id()]=std::move(object);s.dirty=true;
 gmj_load_trace::mark("insert.rebuild_begin",s.imported.size());
 if(!rebuild(s)){s.imported.erase(id.get_id());handles.free(id);s.dirty=was_dirty;return {};}
 gmj_load_trace::mark("insert.rebuild_end");return id;
}
RID MjPhysicsServer3D::scene_import_g1(const RID &r,const String &path,const String &label,const Transform3D &pose){
 auto*s=space(r);if(!s)return {};s->last_error="";
 if(!s->paused||flushing){s->last_error="Pause the space before importing";return {};}
 mjSpec *spec=gmj_import_g1(ProjectSettings::get_singleton()->globalize_path(path),s->last_error);
 if(!spec)return {};
 return scene_insert(*s,spec,label,pose);
}
RID MjPhysicsServer3D::scene_add_box(const RID &r,const String &label,const Transform3D &pose,const Vector3 &size,double mass){
 auto*s=space(r);if(!s)return {};
 if(!size.is_finite()||size.x<=0||size.y<=0||size.z<=0||!std::isfinite(mass)||mass<0){s->last_error="Invalid box size or mass";return {};}
 std::ostringstream xml;xml.imbue(std::locale::classic());xml<<std::setprecision(17)<<"<mujoco><worldbody><body name='box'>";
 if(mass>0)xml<<"<freejoint name='free'/>";
 xml<<"<geom type='box' size='"<<size.x/2<<" "<<size.z/2<<" "<<size.y/2<<"' contype='1' conaffinity='3' mass='"<<(mass>0?mass:1)<<"'/></body></worldbody></mujoco>";
 char error[2048]={};auto*spec=mj_parseXMLString(xml.str().c_str(),nullptr,error,sizeof(error));if(!spec){s->last_error=String::utf8(error);return {};}
 return scene_insert(*s,spec,label,pose);
}
bool MjPhysicsServer3D::scene_remove(const RID &r,const RID &id){
 auto*s=space(r);if(!s)return false;if(!s->paused||flushing){s->last_error="Pause the space before removing objects";return false;}
 auto it=s->imported.find(id.get_id());if(it==s->imported.end()){s->last_error="Unknown object RID in this space";return false;}
 if(it->second->canonical){s->last_error="Canonical source removal must be staged by its owning World";return false;}
 if(it->second->map_slot>=0)return scene_stage_author_remove(r,id);
 auto saved=std::move(it->second);s->imported.erase(it);bool was_dirty=s->dirty;s->dirty=true;
 if(!rebuild(*s)){s->imported[id.get_id()]=std::move(saved);s->dirty=was_dirty;return false;}
 handles.free(id);return true;
}
Array MjPhysicsServer3D::scene_collision_stats(const RID&r) const {auto*s=space(r);return gmj_collision_stats(s?s->model:nullptr);}
Dictionary MjPhysicsServer3D::scene_info(const RID &r) const {
#ifdef GMJ_VIEWER_BENCHMARK
 GmjBenchmarkTimer benchmark_timer{gmj_benchmark_info_us};
#endif
 Dictionary result;result["time"]=0.;result["nbody"]=0;result["ngeom"]=0;result["ncon"]=0;result["njnt"]=0;result["nu"]=0;result["warning_count"]=0;auto*s=space(r);if(!s)return result;result["authoring"]=s->authoring;result["design_pending"]=s->design_blocked;result["design_revision"]=int64_t(s->design_revision);result["committed_design_revision"]=int64_t(s->committed_design_revision);result["compile_status"]=s->compile_status;result["authored_options"]=s->authored_options;if(s->authored_options){result["options"]=gmj_options(s->options);result["authored_option_values"]=gmj_options(s->options);}result["options_source"]="authored";result["paused"]=s->paused;result["has_checkpoint"]=!s->checkpoint.is_empty();result["timestep"]=s->model?s->model->opt.timestep:0.0;result["revision"]=int64_t(s->revision);result["last_error"]=s->last_error;
 Array objects;for(auto &e:s->imported){const auto&o=*e.second;if((o.canonical||o.map_slot>=0)&&!o.has_committed_pose)continue;Dictionary item;item["rid"]=o.rid;item["label"]=o.label;item["prefix"]=String(o.prefix.c_str());item["kind"]=o.canonical?(o.document_owner?"document":"group"):(o.map_slot>=0?"map":"legacy");item["group_id"]=o.group_id;objects.push_back(item);}result["objects"]=objects;
 if(!s->model)return result;auto*m=s->model;auto*d=s->data;result["runtime_options"]=gmj_options(m->opt);result["nbody"]=m->nbody;result["ngeom"]=m->ngeom;result["nlight"]=m->nlight;result["ntex"]=m->ntex;result["headlight_active"]=bool(m->vis.headlight.active);result["npair"]=m->npair;result["nexclude"]=m->nexclude;result["njnt"]=m->njnt;result["nu"]=m->nu;result["nactuator"]=m->nactuator;result["ncon"]=d->ncon;result["time"]=d->time;result["version"]=String(mj_versionString());
 int warnings=0;for(int i=0;i<mjNWARNING;++i)warnings+=d->warning[i].number;result["warning_count"]=warnings;double force_norm=0,warmstart_norm=0;for(int i=0;i<m->nv;++i){force_norm+=std::abs(d->qfrc_applied[i]);warmstart_norm+=std::abs(d->qacc_warmstart[i]);}for(int i=0;i<6*m->nbody;++i)force_norm+=std::abs(d->xfrc_applied[i]);result["applied_force_norm"]=force_norm;result["warmstart_norm"]=warmstart_norm;
 Array contacts;for(int i=0;i<d->ncon;++i){Array pair;for(int side=0;side<2;++side){int g=d->contact[i].geom[side];RID owner;if(g>=0&&g<int(s->geom_owners.size()))owner=s->geom_owners[g].first;pair.push_back(owner);}contacts.push_back(pair);}result["contacts"]=contacts;
 Array details;for(int i=0;i<d->ncon;++i){Dictionary c;auto &contact=d->contact[i];c["distance"]=contact.dist;c["position"]=mj_to_godot(Vector3(contact.pos[0],contact.pos[1],contact.pos[2]));c["friction"]=contact.friction[0];c["condim"]=contact.dim;Array solref,solimp;for(int k=0;k<mjNREF;++k)solref.push_back(contact.solref[k]);for(int k=0;k<mjNIMP;++k)solimp.push_back(contact.solimp[k]);c["solref"]=solref;c["solimp"]=solimp;mjtNum contact_force[6]{};mj_contactForce(m,d,i,contact_force);Array force;for(int k=0;k<6;++k)force.push_back(contact_force[k]);c["force_contact_frame"]=force;mjtNum world_force[3]{};mju_mulMatTVec(world_force,contact.frame,contact_force,3,3);c["force"]=mj_to_godot(Vector3(world_force[0],world_force[1],world_force[2]));c["normal"]=mj_to_godot(Vector3(contact.frame[0],contact.frame[1],contact.frame[2]));Array friction_components;for(int k=0;k<5;++k)friction_components.push_back(contact.friction[k]);c["friction_components"]=friction_components;Array names;for(int side=0;side<2;++side){const char *n=mj_id2name(m,mjOBJ_GEOM,contact.geom[side]);names.push_back(n?String(n):String());}c["geoms"]=names;Array body_names;for(int side=0;side<2;++side){int g=contact.geom[side];const char *n=g>=0?mj_id2name(m,mjOBJ_BODY,m->geom_bodyid[g]):nullptr;body_names.push_back(n?String(n):String());}c["bodies"]=body_names;details.push_back(c);}result["contact_details"]=details;result["center_of_mass"]=mj_to_godot(Vector3(d->subtree_com[0],d->subtree_com[1],d->subtree_com[2]));return result;
}
Dictionary MjPhysicsServer3D::scene_state(const RID &r,const RID &id) const {
#ifdef GMJ_VIEWER_BENCHMARK
 GmjBenchmarkTimer benchmark_timer{gmj_benchmark_state_us};
#endif
 Dictionary result;auto*s=space(r);if(!s||!s->model)return result;auto it=s->imported.find(id.get_id());if(it==s->imported.end()||(it->second->map_slot>=0&&!it->second->has_committed_pose))return result;
 auto&m=*s->model;auto&d=*s->data;auto &object=*it->second;result["property_revision"]=int64_t(it->second->property_revision);result["rid"]=id;result["label"]=it->second->label;
 Dictionary joints,controls,parameters,body_parameters;Array geoms;int body_count=0;
 for(int b=1;b<m.nbody;++b)if(object.owns(mjOBJ_BODY,mj_id2name(&m,mjOBJ_BODY,b))){++body_count;Dictionary props;props["mass"]=m.body_mass[b];props["gravcomp"]=m.body_gravcomp[b];props["center_of_mass"]=mj_to_godot(Vector3(d.xipos[3*b],d.xipos[3*b+1],d.xipos[3*b+2]));Basis basis;for(int row=0;row<3;++row)for(int col=0;col<3;++col)basis[row][col]=d.xmat[9*b+3*row+col];props["transform"]=Transform3D(mj_to_godot(basis),mj_to_godot(Vector3(d.xpos[3*b],d.xpos[3*b+1],d.xpos[3*b+2])));props["inertia"]=Vector3(m.body_inertia[3*b],m.body_inertia[3*b+1],m.body_inertia[3*b+2]);body_parameters[object.local_name(mjOBJ_BODY,mj_id2name(&m,mjOBJ_BODY,b))]=props;}
 for(int j=0;j<m.njnt;++j){const char*n=mj_id2name(&m,mjOBJ_JOINT,j);if(!object.owns(mjOBJ_JOINT,n))continue;int nq=m.jnt_type[j]==mjJNT_FREE?7:(m.jnt_type[j]==mjJNT_BALL?4:1),nv=m.jnt_type[j]==mjJNT_FREE?6:(m.jnt_type[j]==mjJNT_BALL?3:1);PackedFloat64Array q,v;for(int k=0;k<nq;++k)q.push_back(d.qpos[m.jnt_qposadr[j]+k]);for(int k=0;k<nv;++k)v.push_back(d.qvel[m.jnt_dofadr[j]+k]);Dictionary state;state["qpos"]=q;state["qvel"]=v;state["anchor"]=mj_to_godot(Vector3(d.xanchor[3*j],d.xanchor[3*j+1],d.xanchor[3*j+2]));state["axis"]=mj_to_godot(Vector3(d.xaxis[3*j],d.xaxis[3*j+1],d.xaxis[3*j+2]));state["type"]=m.jnt_type[j];joints[object.local_name(mjOBJ_JOINT,n)]=state;}
 for(int a=0;a<m.nactuator;++a){const char*n=mj_id2name(&m,mjOBJ_ACTUATOR,a);if(object.owns(mjOBJ_ACTUATOR,n)){String name=object.local_name(mjOBJ_ACTUATOR,n);int c=m.actuator_ctrladr[a],nc=m.actuator_ctrlnum[a];if(c<0||nc<0||c+nc>m.nu)continue;PackedFloat64Array inputs;for(int k=0;k<nc;++k)inputs.push_back(d.ctrl[c+k]);controls[name]=nc==1?Variant(d.ctrl[c]):Variant(inputs);Dictionary p;PackedFloat64Array activation;for(int k=0;k<m.actuator_actnum[a];++k)activation.push_back(d.act[m.actuator_actadr[a]+k]);p["activation"]=activation;p["gain"]=m.actuator_gainprm[mjNGAIN*a];p["position_bias"]=m.actuator_biasprm[mjNBIAS*a+1];p["velocity_bias"]=m.actuator_biasprm[mjNBIAS*a+2];parameters[name]=p;}}
 for(int g=0;g<m.ngeom;++g)if(object.owns(mjOBJ_GEOM,mj_id2name(&m,mjOBJ_GEOM,g))){Dictionary geo;geo["name"]=String(mj_id2name(&m,mjOBJ_GEOM,g));geo["transform"]=geom_pose(&d,g);geoms.push_back(geo);}
 result["bodies"]=body_parameters;result["actuator_parameters"]=parameters;result["body_count"]=body_count;result["joints"]=joints;result["controls"]=controls;result["geoms"]=geoms;return result;
}
bool MjPhysicsServer3D::scene_set_control(const RID &r,const RID &id,const String &joint,double target){
 auto*s=space(r);if(!s||!s->model||!std::isfinite(target))return false;auto it=s->imported.find(id.get_id());if(it==s->imported.end())return false;
 std::string name=it->second->resolve(mjOBJ_ACTUATOR,joint+String("_position"));if(name.empty())return false;int a=mj_name2id(s->model,mjOBJ_ACTUATOR,name.c_str());if(a<0||s->model->actuator_ctrlnum[a]!=1)return false;int c=s->model->actuator_ctrladr[a];if(c<0||c>=s->model->nu||target<s->model->actuator_ctrlrange[2*c]||target>s->model->actuator_ctrlrange[2*c+1])return false;s->data->ctrl[c]=target;return true;
}
Array MjPhysicsServer3D::scene_geometry(const RID &r,const RID &id) const {
 Array result;auto*s=space(r);if(!s||!s->model)return result;auto it=s->imported.find(id.get_id());if(it==s->imported.end()||(it->second->map_slot>=0&&!it->second->has_committed_pose))return result;auto*m=s->model;
 for(int g=0;g<m->ngeom;++g){const char*n=mj_id2name(m,mjOBJ_GEOM,g);if(!it->second->owns(mjOBJ_GEOM,n))continue;
  Dictionary geo;geo["name"]=String(n);geo["type"]=m->geom_type[g];geo["body_mass"]=m->body_mass[m->geom_bodyid[g]];geo["visual"]=m->geom_group[g]==1;geo["transform"]=geom_pose(s->data,g);geo["size"]=Vector3(m->geom_size[3*g],m->geom_size[3*g+2],m->geom_size[3*g+1]);geo["source_size"]=Vector3(m->geom_size[3*g],m->geom_size[3*g+1],m->geom_size[3*g+2]);geo["condim"]=m->geom_condim[g];geo["priority"]=m->geom_priority[g];geo["solmix"]=m->geom_solmix[g];geo["margin"]=m->geom_margin[g];geo["gap"]=m->geom_gap[g];geo["contype"]=m->geom_contype[g];geo["conaffinity"]=m->geom_conaffinity[g];geo["plugin"]=m->geom_plugin[g];Array friction,solref,solimp;for(int k=0;k<3;++k)friction.push_back(m->geom_friction[3*g+k]);for(int k=0;k<mjNREF;++k)solref.push_back(m->geom_solref[mjNREF*g+k]);for(int k=0;k<mjNIMP;++k)solimp.push_back(m->geom_solimp[mjNIMP*g+k]);geo["friction"]=friction;geo["solref"]=solref;geo["solimp"]=solimp;
  geo["color"]=Color(m->geom_rgba[4*g],m->geom_rgba[4*g+1],m->geom_rgba[4*g+2],m->geom_rgba[4*g+3]);
  if(m->geom_type[g]==mjGEOM_MESH||m->geom_type[g]==mjGEOM_SDF){int mesh=m->geom_dataid[g];PackedVector3Array vertices,normals;
   for(int f=0;f<m->mesh_facenum[mesh];++f){Vector3 triangle[3];for(int k=0;k<3;++k){int v=m->mesh_vertadr[mesh]+m->mesh_face[3*(m->mesh_faceadr[mesh]+f)+k];auto*p=m->mesh_vert+3*v;triangle[k]=mj_to_godot(Vector3(p[0],p[1],p[2]));}Vector3 normal=(triangle[1]-triangle[0]).cross(triangle[2]-triangle[0]).normalized();for(int k:{0,2,1}){vertices.push_back(triangle[k]);normals.push_back(normal);}}
   geo["vertices"]=vertices;geo["normals"]=normals;
  }
  result.push_back(geo);
 }
 return result;
}
} // namespace godot
