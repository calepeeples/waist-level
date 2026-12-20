"""Bake procedural material normals to per-object tangent-space maps.

Run ONLY in an isolated Blender MCP CLI process after it opens SOURCE_BLEND.
Never execute in an interactive session containing unsaved work: this script
replaces scene meshes in memory and saves a derived file. No source is saved.
Outputs are put in a new timestamp/UUID-named directory beside this script.
The derived blend is an intermediate, NOT a configured USDZ export.
"""
import bpy
import json
import os
import re
import traceback
import uuid
from datetime import datetime
from pathlib import Path

SOURCE_BLEND = Path.home() / 'Documents/Waist-Level-Finder/Waist-Level-Finder-Product-verysimple.blend'
OUTPUT_ROOT = Path.home() / 'Documents/Waist-Level-Finder/ImmersiveFinder/Baking'
RESOLUTION = 1024
SAMPLES = 32
BAKE_MARGIN = 8
# Restricting names is optional; None means all scene mesh objects, including hood.
OBJECT_NAMES = None


def slug(name):
    return re.sub(r'[^A-Za-z0-9_-]+', '_', name).strip('_')[:80] or 'mesh'


def json_write(path, value):
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False), encoding='utf-8')


def source_uv_name(mesh):
    # Shader's implicit UV is the render-active UV, not necessarily the edit UV.
    for layer in mesh.uv_layers:
        if layer.active_render:
            return layer.name
    return mesh.uv_layers.active.name if mesh.uv_layers.active else None


def rewrite_implicit_uv(material, uv_name, warnings):
    """Pin top-level implicit image and Texture Coordinate UV to original UV.

    Node groups are deliberately not edited: doing so could mutate shared node
    groups. Their internal implicit coordinates require manual inspection.
    """
    if not material or not material.use_nodes:
        return
    nodes, links = material.node_tree.nodes, material.node_tree.links
    if any(n.type == 'GROUP' for n in nodes):
        warnings.append('Material %s uses node groups; implicit UVs inside groups are NOT pinned; inspect manually.' % material.name)
    targets = [n for n in nodes if n.type == 'TEX_IMAGE' and not n.inputs['Vector'].is_linked]
    texcoords = [n for n in nodes if n.type == 'TEX_COORD' and n.outputs.get('UV') and n.outputs['UV'].is_linked]
    if not targets and not texcoords:
        return
    if not uv_name:
        warnings.append('Material %s uses implicit UV but mesh had no original UV; bake may change its appearance.' % material.name)
        return
    uv = nodes.new('ShaderNodeUVMap')
    uv.name = '__OriginalUV_for_bake__'
    uv.uv_map = uv_name
    for node in targets:
        links.new(uv.outputs['UV'], node.inputs['Vector'])
    for node in texcoords:
        for link in list(node.outputs['UV'].links):
            destination = link.to_socket
            links.remove(link)
            links.new(uv.outputs['UV'], destination)


def select_only(obj):
    if bpy.context.object and bpy.context.object.mode != 'OBJECT':
        bpy.ops.object.mode_set(mode='OBJECT')
    bpy.ops.object.select_all(action='DESELECT')
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj


def make_bake_uv(obj):
    mesh = obj.data
    # Preserve even an existing BakeUV, and record the actual new name.
    original_names = [uv.name for uv in mesh.uv_layers]
    original_coords = {uv.name: [tuple(loop.uv) for loop in uv.data] for uv in mesh.uv_layers}
    # Adding a layer can invalidate RNA references to CustomData layers. Capture
    # the new name immediately, then reacquire layers by name after each change.
    new_name = mesh.uv_layers.new(name='BakeUV').name
    if new_name in original_names:
        raise RuntimeError('New bake UV name collides with an original UV')
    mesh.uv_layers.active_index = mesh.uv_layers.find(new_name)
    if mesh.uv_layers.active_index < 0 or mesh.uv_layers.active.name != new_name:
        raise RuntimeError('Could not activate the new bake UV layer')
    mesh.uv_layers[new_name].active_render = True
    select_only(obj)
    bpy.ops.object.mode_set(mode='EDIT')
    try:
        bpy.ops.mesh.select_all(action='SELECT')
        result = bpy.ops.uv.smart_project(island_margin=0.03)
        if 'FINISHED' not in result:
            raise RuntimeError('Smart UV Project did not finish: %r' % result)
    finally:
        bpy.ops.object.mode_set(mode='OBJECT')
    layer = mesh.uv_layers.get(new_name)
    if layer is None or mesh.uv_layers.active.name != new_name or not layer.active_render:
        raise RuntimeError('Bake UV layer changed during unwrap')
    for name, before in original_coords.items():
        original_layer = mesh.uv_layers.get(name)
        if original_layer is None or [tuple(loop.uv) for loop in original_layer.data] != before:
            raise RuntimeError('Original UV layer %s was modified during unwrap' % name)
    if not layer.data:
        raise RuntimeError('No UV loops generated')
    # Catch entirely degenerate layouts; this does not prove absence of overlaps.
    coords = [tuple(loop.uv) for loop in layer.data]
    if max(p[0] for p in coords) - min(p[0] for p in coords) < 1e-7 or max(p[1] for p in coords) - min(p[1] for p in coords) < 1e-7:
        raise RuntimeError('Generated UV layout is degenerate')
    return layer.name


def main():
    actual = Path(bpy.data.filepath).resolve() if bpy.data.filepath else None
    if actual != SOURCE_BLEND.resolve():
        raise RuntimeError('Open the exact source blend in an isolated MCP CLI process first; current file: %s' % actual)
    run_dir = OUTPUT_ROOT / ('run_' + datetime.now().strftime('%Y%m%d_%H%M%S') + '_' + uuid.uuid4().hex[:8])
    run_dir.mkdir(parents=True, exist_ok=False)
    report = {'source': str(actual), 'run_dir': str(run_dir), 'resolution': RESOLUTION,
              'samples': SAMPLES, 'objects': [], 'warnings': [], 'errors': [], 'status': 'running'}
    report_path = run_dir / 'report.json'
    json_write(report_path, report)
    try:
        scene = bpy.context.scene
        scene.render.engine = 'CYCLES'
        scene.cycles.samples = SAMPLES
        scene.cycles.device = 'CPU'
        scene.render.bake.use_selected_to_active = False
        scene.render.bake.margin = BAKE_MARGIN
        # Fix external paths before saving to a different directory.
        for image in bpy.data.images:
            if image.source == 'FILE' and image.filepath and not image.packed_file:
                image.filepath = bpy.path.abspath(image.filepath, library=image.library)
        originals = [o for o in list(scene.objects) if o.type == 'MESH' and (OBJECT_NAMES is None or o.name in OBJECT_NAMES)]
        if not originals:
            raise RuntimeError('No matching scene meshes')
        if OBJECT_NAMES is not None:
            missing = sorted(set(OBJECT_NAMES) - {o.name for o in originals})
            if missing:
                raise RuntimeError('Requested meshes not found: %s' % missing)
        depsgraph = bpy.context.evaluated_depsgraph_get()
        derived = []
        # Evaluate before changing/removing originals, preserving modifier inputs.
        for original in originals:
            evaluated = original.evaluated_get(depsgraph)
            mesh = bpy.data.meshes.new_from_object(evaluated, preserve_all_data_layers=True, depsgraph=depsgraph)
            obj = bpy.data.objects.new(original.name + '__baked', mesh)
            scene.collection.objects.link(obj)
            obj.matrix_world = original.matrix_world.copy()
            obj.hide_render = False
            obj.hide_set(False)
            derived.append((original, obj))
        for index, (original, obj) in enumerate(derived):
            entry = {'source_object': original.name, 'derived_object': obj.name, 'warnings': []}
            report['objects'].append(entry)
            try:
                if not obj.data.polygons:
                    raise RuntimeError('Evaluated mesh has no polygons')
                entry['vertices'] = len(obj.data.vertices)
                entry['polygons'] = len(obj.data.polygons)
                entry['original_uvs'] = [u.name for u in obj.data.uv_layers]
                original_uv = source_uv_name(obj.data)
                entry['original_render_uv'] = original_uv
                # Unique per-object copies prevent modifications to shared materials.
                for i, mat in enumerate(obj.data.materials):
                    if mat:
                        obj.data.materials[i] = mat.copy()
                        rewrite_implicit_uv(obj.data.materials[i], original_uv, entry['warnings'])
                    else:
                        fallback = bpy.data.materials.new('BakeFallback_%s_%d' % (slug(obj.name), i))
                        fallback.use_nodes = True
                        obj.data.materials[i] = fallback
                if not obj.data.materials:
                    fallback = bpy.data.materials.new('BakeFallback_' + slug(obj.name))
                    fallback.use_nodes = True
                    obj.data.materials.append(fallback)
                uv_name = make_bake_uv(obj)
                entry['bake_uv'] = uv_name
                name = '%03d_%s_normal.png' % (index, slug(original.name))
                image = bpy.data.images.new('BakeNormal_%03d' % index, width=RESOLUTION, height=RESOLUTION, alpha=True, float_buffer=False)
                image.colorspace_settings.name = 'Non-Color'
                image.generated_color = (0.5, 0.5, 1.0, 1.0)
                image.filepath_raw = str(run_dir / name)
                image.file_format = 'PNG'
                # The active image node in EVERY material is the Cycles bake target.
                for mat in obj.data.materials:
                    if not mat.use_nodes:
                        mat.use_nodes = True
                    nodes = mat.node_tree.nodes
                    for node in nodes:
                        node.select = False
                    target = nodes.new('ShaderNodeTexImage')
                    target.name = '__BakeTarget__'
                    target.image = image
                    target.select = True
                    nodes.active = target
                select_only(obj)
                result = bpy.ops.object.bake(type='NORMAL', normal_space='TANGENT', normal_r='POS_X', normal_g='POS_Y', normal_b='POS_Z', use_clear=True)
                if 'FINISHED' not in result:
                    raise RuntimeError('Bake did not finish: %r' % result)
                image.save()
                if not Path(image.filepath_raw).is_file() or Path(image.filepath_raw).stat().st_size == 0:
                    raise RuntimeError('Image not written')
                entry.update({'image': str(run_dir / name), 'image_bytes': Path(image.filepath_raw).stat().st_size, 'status': 'baked'})
            except Exception as exc:
                entry['status'] = 'failed'
                entry['error'] = str(exc)
                entry['traceback'] = traceback.format_exc()
                report['errors'].append('%s: %s' % (original.name, exc))
            json_write(report_path, report)
        if report['errors']:
            raise RuntimeError('One or more meshes failed; no derived blend was saved')
        # Preserve all non-mesh scene objects. Selected original meshes are replaced.
        for original, obj in derived:
            bpy.data.objects.remove(original, do_unlink=True)
        derived_path = run_dir / 'derived_baked.blend'
        bpy.ops.wm.save_as_mainfile(filepath=str(derived_path), copy=True)
        if not derived_path.is_file():
            raise RuntimeError('Derived blend was not written')
        report['derived_blend'] = str(derived_path)
        report['warnings'].append('Derived materials retain procedural normals; baked PNGs are target images only, not wired into shader or export.')
        report['warnings'].append('Verify UV overlap, tangent convention, modifier evaluation, image color space and visual fidelity in the final runtime.')
        report['status'] = 'complete'
    except Exception as exc:
        report['status'] = 'failed'
        report['errors'].append(str(exc))
        report['traceback'] = traceback.format_exc()
        raise
    finally:
        json_write(report_path, report)
        print('BAKE_REPORT=' + str(report_path))


main()
