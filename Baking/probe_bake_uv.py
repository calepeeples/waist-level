"""Read-only probe: execute via Blender MCP CLI on source and derived separately.

Returns `result` and prints JSON. Compare evaluated-source UV hashes against
corresponding derived UV hashes; run on a copy/opened file, never saves.
"""
import bpy
import hashlib
import json
import struct


def uv_info(mesh):
    layers = []
    for uv in mesh.uv_layers:
        digest = hashlib.sha256()
        for loop in uv.data:
            digest.update(struct.pack('<ff', *loop.uv))
        layers.append({'name': uv.name, 'render': uv.active_render,
                       'loops': len(uv.data), 'sha256_f32': digest.hexdigest()})
    return {'layers': layers, 'active': mesh.uv_layers.active.name if mesh.uv_layers.active else None}


def scan_tree(tree, path, stack):
    if not tree or tree.as_pointer() in stack:
        return []
    stack = stack | {tree.as_pointer()}
    found = []
    for node in tree.nodes:
        node_path = path + '/' + node.name
        if node.type == 'TEX_IMAGE' and node.inputs.get('Vector') and not node.inputs['Vector'].is_linked:
            found.append({'path': node_path, 'issue': 'image implicit vector'})
        if node.type == 'TEX_COORD' and node.outputs.get('UV') and node.outputs['UV'].is_linked:
            found.append({'path': node_path, 'issue': 'texture coordinate UV output linked'})
        if node.type == 'UVMAP':
            found.append({'path': node_path, 'issue': 'UV Map node', 'uv_map': node.uv_map})
        if node.type == 'GROUP' and node.node_tree:
            found.extend(scan_tree(node.node_tree, node_path, stack))
    return found


graph = bpy.context.evaluated_depsgraph_get()
objects = []
for obj in bpy.context.scene.objects:
    if obj.type != 'MESH':
        continue
    evaluated = obj.evaluated_get(graph)
    mesh = bpy.data.meshes.new_from_object(evaluated, preserve_all_data_layers=True, depsgraph=graph)
    try:
        materials = []
        for mat in mesh.materials:
            if mat and mat.use_nodes:
                materials.append({'name': mat.name, 'uv_nodes': scan_tree(mat.node_tree, mat.name, set())})
        objects.append({'object': obj.name, 'uv': uv_info(mesh), 'materials': materials})
    finally:
        bpy.data.meshes.remove(mesh)
result = {'blend': bpy.data.filepath, 'objects': objects}
print('UV_PROBE=' + json.dumps(result, sort_keys=True))
