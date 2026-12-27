# `cad.*`: the experimental Design tool (T72)

Core: `Core/src/CadDesign.cpp`. Document, sketches and geometry are upstream's `libslic3r/CAD` (library `orcacore_cad`); most
actions and queries are the desktop's own (`McpControl.cpp`, extracted at build time), so their arguments are the ones there.
The tool is shown when the app setting `enable_cad_feature` is on (off by default, as on the desktop).

**Rules**
- The document belongs to the project: `Model::cad_recipe`, saved in the 3MF (`Metadata/orca_cad.bin`). The first `cad.*` call in a
  project restores it. New project, open project: the document goes. Plate undo leaves it alone; the tool has its own undo.
- Every editing command answers `{ok, error, …, scene}`. `ok: false` with `error` is a rejected edit: the document is as before.
  Wrong arguments are a command error.
- Face and edge numbers hold for one `generation`. Pass the `generation` they were read at; stale ones are refused.

| Command | Arguments | Answer |
|---|---|---|
| `cad.state` | | the scene: `features[index,type,name,enabled]` (a Sketch also has `lines[entity,construction]`, the lines a Revolve can turn around through `revolve_axis_entity`), `bodies[index,name,user_name,color,sheet,bbox,feature]` (`feature` = the feature that made it), `bodies_hidden`, `variables`, `undo`, `redo`, `conflicts`, `error`, `generation`, `modeling_origin` |
| `cad.query_topology` | `body` | `faces[id,centroid,normal,kind,radius,axis]`, `edges[id,length,p0,p1,kind,radius,center]`, `generation` |
| `cad.measure`, `cad.mass_properties`, `cad.slice_body`, `cad.validate_against`, `cad.check_interference` | as on the desktop | read only |
| `cad.list_verbs` | `applicable_only`, `sketch_mode` | the desktop's menu table, filtered by the current selection |
| `cad.verbs` | | the whole table (`DesignOffer.hpp`), translated: `rows[name,flat]`, `verbs[id,name,row,key,action,refusal,accepts,bodies,sketches,sheet,sketch,family,icon,hint]`; `accepts` is a bit mask over the `offer` number of `cad.sketch` and `cad.context` |
| `cad.feature.defaults`, `cad.feature.get` | `index` | every field of a feature by its C++ name; enums as numbers |
| `cad.feature.add` | `type`, `name`, `plane`, `fields` | `index` |
| `cad.feature.set` | `index`, `fields` (only the changed ones) | |
| `cad.feature.rename/remove/move/enable` | `index` + `name` / – / `delta` / `enabled` | |
| `cad.extrude`, `revolve`, `fillet`, `chamfer`, `hole`, `hole_styled`, `hole_standard`, `boolean`, `pattern`, `pattern_on_curve`, `shell`, `rib`, `surface_*`, `thicken_surface`, `draft`, `mirror`, `transform`, `thicken`, `split`, `project`, `delete_face`, `bridge`, `axis`, `coordsys`, `helix`, `mate`, `import_step`, `import_mesh` | as on the desktop | index of the new feature |
| `cad.set_variable`, `cad.set_feature_expr`, `cad.remove_variable` | `name`, `expr` / `feature`, `field`, `expr` / `name` | |
| `cad.body.set` | `index`, any of `hidden`, `name`, `color` ([r,g,b] or null), `move` ([x,y,z]) | |
| `cad.undo`, `cad.redo`, `cad.clear` | | |
| `cad.commit` | `mode`: `bodies` (each its own object) or `assembly` (one object with parts) | `objects`, `project` |
| `cad.export_step` | `path` | |

A sketch is a `Sketch` feature: `fields.entities` (`{type: line, p0, p1}`, `circle` with `center, radius`, `arc` with `center, radius,
start_angle, end_angle`, …) and `fields.entity_constraints` (`{type, ea, ra, eb, rb, ec, rc, value}`: `SketchConstraintType`, entity
numbers, `SketchPointRole` P0 0, P1 1, Center 2; horizontal, vertical and distance name two points). They are solved when the
sketch is added or changed; contradictions are refused.

Sketch constraints are solved by SolveSpace's library (`Vendor/SolveSpaceLib`, as OrcaSlicer pins it).

## The Design view, the sketch tool and the model tools

`cad.view.open` replaces the plate in the 3D view with the design; `cad.view.close` brings it back. While it is open, touches go to
`-[OCViewport designTouch:atX:y:modifiers:]` (points; kinds press, drag, release, cancel, double tap, long press, hover; modifiers
1 Option, 2 Control or Command, 4 Shift). YES to a press: the tool has the gesture. NO: the finger moves the camera, but its drags
and release are still sent, because a release that did not move is a tap. It never waits for the engine.

| Command | Arguments | Answer |
|---|---|---|
| `cad.view.open`, `cad.view.close`, `cad.view.state` | | `sketch` (the `cad.sketch` event); open also `scene` |
| `cad.view.show` | `planes`, `bed`, `axes` | each optional; `planes` and `bed` are kept in the app settings (`design_show_origin`, `design_show_bed`), `axes` lasts until the view closes, as on the desktop. State: `cad.sketch` event, `show{planes, bed, axes}`. Datum planes and mate connectors of the recipe are always drawn. |
| `cad.view.highlight`, `cad.view.select`, `cad.view.normal` | `feature` / `body`, `face?` / – | |
| `cad.sketch.begin` | `base` 0 to 2 (reference plane) or `face {body, face}`; nothing: the user taps one | |
| `cad.sketch.edit` | `index` | |
| `cad.sketch.finish`, `cad.sketch.exit`, `cad.sketch.cancel` | | |
| `cad.sketch.tool` | `mode`: select, dimension, polyline, line, corner_rect, center_rect, oblique_rect, rounded_rect, center_circle, two_point_circle, point, three_point_circle, three_point_arc, tangent_arc, center_arc, slot, arc_slot, polygon, ellipse, ellipse_arc, bspline, fillet, chamfer, offset, mirror, trim, extend, move, rotate, scale, array, polar_array, transform_art, constrain | |
| `cad.sketch.construction`, `cad.sketch.construction_selection`, `cad.sketch.polygon` | `on` / – / `sides`, `circumscribed` | |
| `cad.sketch.undo`, `redo`, `delete`, `clear_selection`, `end_chain`, `confirm`, `abort` | | |
| `cad.sketch.select`, `cad.sketch.add`, `cad.sketch.heal`, `cad.sketch.describe` | `indices` / `entities` / `tolerance`, `ignore_construction` / – | |
| `cad.sketch.constrain`, `cad.sketch.constraint.remove`, `cad.sketch.constraint.select`, `cad.sketch.dimension` | `type` / `index` / `index` / `value` | |
| `cad.value`, `cad.value.cancel` | `text` | the inline value box (`value` in the event) |
| `cad.tool.set` | `type` or `index`; `fields`, `base`, `pick`, `slot`, `thread_standard` | `tool` (the `cad.tool` event); without arguments the open tool, previewed again |
| `cad.tool.confirm`, `cad.tool.cancel` | | as an edit, with `tool` |
| `cad.move` | `body` | `tool` with type `Move`; confirm keeps the place, cancel puts the body back |
| `cad.thread_standards` | | `standards[name,diameter,pitch]` |
| `cad.view.section` | `on?`, `z?`, `upper?` | A level cut through the bodies, half way up at first; no argument switches it. `sketch.section` is `{on, z, upper, min, max}`. |
| `cad.place_on_face` | – | The picked face goes flat on the bed. The body moves, the design does not change. Answers `scene`. |
| `cad.text` | `text?`, `font?` (path, empty: the built-in font), `height?`, `index?`, `add?` | Answers `ok, size, status`. The first words make a new sketch "Text N" on the picked face, the picked plane or XY, with its placement handles; later calls change it. `index` opens a text that is already there. With a sketch open nothing is drawn until `add` is true: then the outlines join the sketch. |
| `cad.svg` | `path` | The same for a drawing: "SVG N". |
| `cad.art.edit`, `cad.art.confirm`, `cad.art.cancel` | `index` / – / – | Scale and move a text or drawing. `sketch.art` is `{on, feature, new, name, text, font, height, offset, scale, size}`. Cancel takes a new one out again. |

| Event | Data |
|---|---|
| `cad.sketch` | `open, active, mode, choosing_plane, edit_index, construction, step, picks, readout, offer, highlight, show{planes,bed}, entities, constraints[], selected_constraint, selection, can_undo, can_redo, pending, solve{dof,ok,any}, metrics{length,angle,locked}, dimension{kind,value}, pick{body,face,edge,edges,vertex,plane}, loop{feature,region,entity}, value{open,title,text,error,x,y}` |
| `cad.changed` | the scene |
| `cad.tool` | `on, type, title, index, fields, ok, status, slot, arm, preview, on_face` |
| `cad.tool.open` | the view asks for a tool: `type`, `sketch_ref`, `region` |
| `cad.context` | `x, y` (points) and `offer`: show the menu of what fits there |
| `cad.notice` | `text`, `error` |
