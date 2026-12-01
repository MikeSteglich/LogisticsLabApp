/// OSM map with the nodes, the edges of the network and the solution.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;

import '../app_state.dart';
import '../model/scenario.dart';
import '../model/solution_analysis.dart';
import '../modules/modules.dart';
import 'messages.dart';
import 'theme.dart';

class MapView extends StatefulWidget {
  /// false in tests - they have no network and no cache directory for the tiles
  static bool showTiles = true;

  final AppState state;
  const MapView({super.key, required this.state});

  @override
  State<MapView> createState() => _MapViewState();
}

class _MapViewState extends State<MapView> {
  final _map = MapController();
  bool _showSolution = true;
  bool _showNetwork = true;
  bool _showLabels = true;
  bool _showCover = true; // the circles of the covering radius
  bool _layersOpen = false; // the switches of the layers - closed: a small button

  // edge under the mouse - index in the edges of the network or in the connections of the solution
  final _edgeHit = LayerHitNotifier<int>(null);
  final _flowHit = LayerHitNotifier<int>(null);
  bool _ready = false;
  int _fitted = -1; // AppState.geometry of the last fit
  Timer? _fitTimer;

  AppState get s => widget.state;

  @override
  void dispose() {
    _edgeHit.dispose();
    _flowHit.dispose();
    _fitTimer?.cancel();
    super.dispose();
  }

  /// closest zoom when the map shows a problem - street level: a problem in a small area fills the map too
  static const _fitMaxZoom = 18.0;

  /// shows the nodes of the problem (all nodes without problem or relevant nodes)
  void _fitProblem() {
    final relevant = [
      for (final n in s.scenario.nodes)
        if (s.problem == null || s.isRelevant(n)) n.position,
    ];
    final points = relevant.isNotEmpty ? relevant : [for (final n in s.scenario.nodes) n.position];
    if (!_ready || points.isEmpty) return;
    _map.fitCamera(CameraFit.coordinates(coordinates: points, padding: const EdgeInsets.all(56), maxZoom: _fitMaxZoom));
  }

  /// shows all nodes - after opening a file and whenever nodes or their coordinates change
  void _fitAll() {
    _fitted = s.geometry;
    final points = [for (final n in s.scenario.nodes) n.position];
    if (!_ready || points.isEmpty || !mounted) return;
    _map.fitCamera(CameraFit.coordinates(coordinates: points, padding: const EdgeInsets.all(56), maxZoom: _fitMaxZoom));
  }

  void _scheduleFit() {
    if (s.geometry == _fitted) return;
    // set by a click into the map: the node is in view, the map keeps its section
    if (s.geometry == s.clickedGeometry) {
      _fitted = s.geometry;
      return;
    }
    _fitTimer?.cancel();
    // a new file at once, typed coordinates only after a short pause - the map does not jump with every key
    _fitTimer = Timer(s.dirty ? const Duration(milliseconds: 600) : Duration.zero, _fitAll);
  }

  SolutionAnalysis? _analysis;

  @override
  Widget build(BuildContext context) {
    final nodes = s.scenario.nodes;
    _analysis = _showSolution ? s.analysis : null;
    _scheduleFit();
    return Stack(
      children: [
        FlutterMap(
          mapController: _map,
          options: MapOptions(
            initialCenter: const LatLng(52.4, 13.4),
            onPositionChanged: (camera, _) =>
                s.mapSection = (camera.visibleBounds.southWest, camera.visibleBounds.northEast),
            initialZoom: 8,
            onMapReady: () {
              _ready = true;
              _fitAll();
            },
            backgroundColor: Ui.mapBackground,
            onTap: (_, p) {
              if (_layersOpen) setState(() => _layersOpen = false); // a click on the map closes the layers
              s.tapMap(p);
            },
            interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
          ),
          children: [
            if (MapView.showTiles)
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'de.th-wildau.logisticslab',
              ),
            if (_showNetwork)
              _hitLayer(
                PolylineLayer<int>(polylines: _networkLines(), hitNotifier: _edgeHit, minimumHitbox: 12),
                _edgeHit,
                (i) => s.selectEdge(i, showTab: true),
              ),
            // set and maximal covering: the radius around the candidates (distances)
            if (_showCover)
              if (_coverCircles() case final circles when circles.isNotEmpty) CircleLayer(circles: circles),
            // pickup and delivery: from every pickup a dashed line to its delivery node
            if (s.spec?.type == 'pdp') PolylineLayer(polylines: _requestLines()),
            if (_showSolution)
              _hitLayer(
                // the camera for the lines side by side - built again with every move and zoom
                Builder(
                  builder: (context) => PolylineLayer<int>(
                    polylines: _solutionLines(MapCamera.of(context)),
                    hitNotifier: _flowHit,
                    minimumHitbox: 12,
                  ),
                ),
                _flowHit,
                (i) => s.selectFlow(i, showTab: true),
              ),
            if (_showLabels) _LabelLayer(labels: _labels(), obstacles: [for (final n in nodes) n.position]),
            // the candidates below the other nodes - one at the place of a customer stays visible around it
            MarkerLayer(
              markers: [
                for (final n in nodes)
                  if (n.roles.contains('candidate')) _symbol(n),
                for (final n in nodes)
                  if (!n.roles.contains('candidate')) _symbol(n),
                // continuous location: the locations found
                if (_showSolution)
                  for (final MapEntry(:key, :value) in s.foundLocations.entries)
                    Marker(
                      point: value,
                      width: Ui.minTarget,
                      height: Ui.minTarget,
                      child: Tooltip(
                        richMessage: _foundInfo(key, value),
                        waitDuration: const Duration(milliseconds: 300),
                        child: GestureDetector(
                          onTap: () => s.highlightNode(key),
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: Center(child: _markShape(_Mark.location, Ui.candidate, Ui.candidateDark, size: 20)),
                          ),
                        ),
                      ),
                    ),
              ],
              rotate: false,
            ),
            // required by the licence of OpenStreetMap (ODbL) and the tile policy - the other credits are in the about
            // dialog
            Align(
              alignment: Alignment.bottomLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                color: const Color(0xD9FFFFFF),
                child: Text(
                  '© ${s.strings('ui.osm.contributors')}',
                  style: const TextStyle(fontSize: 11, color: Ui.textMuted),
                ),
              ),
            ),
          ],
        ),
        Positioned(
          top: 12,
          left: 12,
          right: 220,
          child: Align(alignment: Alignment.topLeft, child: _tools()),
        ),
        _hoverCard(),
        Positioned(top: 12, right: 12, child: _layers()),
        // above the attribution of OSM at the bottom left, beside the zoom buttons
        Positioned(
          left: 12,
          right: 72,
          bottom: 30,
          child: Align(alignment: Alignment.bottomLeft, child: _legend()),
        ),
        Positioned(bottom: 36, right: 12, child: _zoom()),
      ],
    );
  }

  /// hint while a position or an edge is set on the map, else the button "draw edge" (with a network)
  Widget _tools() {
    final t = s.strings;
    final hint = s.placing
        ? t('ui.node.placeHint')
        : s.addingNodes
        ? t('ui.node.addHint')
        : s.drawingEdge
        ? t(s.edgeStart == null ? 'ui.edge.drawStart' : 'ui.edge.drawEnd')
        : null;
    if (hint == null) {
      // small buttons with a tooltip - like the layers and the zoom
      return Container(
        decoration: BoxDecoration(
          color: Ui.surface,
          border: Border.all(color: Ui.border),
          borderRadius: BorderRadius.circular(Ui.radius),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _mapButton(Icons.add_location_alt_outlined, t('ui.node.addOnMap'), () => s.setAddingNodes(true)),
            if (s.network != null) ...[
              const SizedBox(height: _buttonSize, child: VerticalDivider(width: 1)),
              _mapButton(Icons.timeline, t('ui.edge.draw'), () => s.setDrawingEdge(true)),
            ],
          ],
        ),
      );
    }
    return _panel(
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            s.placing
                ? Icons.ads_click
                : s.addingNodes
                ? Icons.add_location_alt_outlined
                : Icons.timeline,
            size: 18,
            color: Ui.accent,
          ),
          const SizedBox(width: 8),
          Flexible(child: Text(hint, style: const TextStyle(fontSize: 13))),
          const SizedBox(width: 4),
          IconButton(
            tooltip: t('ui.cancel'),
            icon: const Icon(Icons.close, size: 18),
            onPressed: () => s.placing
                ? s.setPlacing(false)
                : s.addingNodes
                ? s.setAddingNodes(false)
                : s.setDrawingEdge(false),
          ),
        ],
      ),
    );
  }

  //*********** layers ************

  List<Polyline<int>> _networkLines() {
    final net = s.network;
    if (net == null) return const [];
    final edges = net.edges;
    final withSolution = _showSolution && s.connections.isNotEmpty;
    // the selected edge last - on top
    final order = [
      for (var i = 0; i < edges.length; i++)
        if (i != s.selectedEdge) i,
      ?s.edge == null ? null : s.selectedEdge,
    ];
    return [
      for (final i in order)
        if (s.scenario.node(edges[i].from) case final a?)
          if (s.scenario.node(edges[i].to) case final b?)
            i == s.selectedEdge
                ? Polyline(
                    hitValue: i,
                    points: s.edgePoints(a.position, b.position),
                    color: Ui.highlightMap, // as a connection of the solution chosen in its table
                    strokeWidth: 5,
                    borderColor: Colors.white,
                    borderStrokeWidth: 1,
                    strokeCap: StrokeCap.round,
                    strokeJoin: StrokeJoin.round,
                  )
                : Polyline(
                    // solid - dashes of overlapping edges merge into solid lines; beside a solution thin, pale and
                    // dashed: the unused edges stand back, the used edges (blue) are on top
                    hitValue: i,
                    points: s.edgePoints(a.position, b.position),
                    color: withSolution ? Ui.network.withValues(alpha: 0.45) : Ui.network,
                    strokeWidth: withSolution ? 2 : 3,
                    pattern: withSolution ? StrokePattern.dashed(segments: const [6, 5]) : const StrokePattern.solid(),
                    borderColor: Colors.white,
                    borderStrokeWidth: withSolution ? 0 : 1,
                    strokeCap: StrokeCap.round,
                    strokeJoin: StrokeJoin.round,
                  ),
    ];
  }

  /// connections of the solution - the selected one last, so that it is drawn on top
  List<_Flow> _flows() {
    final list = s.connections;
    // several tours (vrp): a colour per tour
    final tours = {for (final a in list) a['route']}.whereType<int>().length;
    final found = s.foundLocations;
    final points = [
      for (final a in list)
        // a location found (continuous location): a straight line - the distances are great-circle distances
        if (found[a['from']] case final f?)
          if (s.scenario.node(a['to'] as String) case final to?) (a, [f, to.position]) else (a, const <LatLng>[])
        else if (s.scenario.node(a['from'] as String) case final from?)
          if (s.scenario.node(a['to'] as String) case final to?)
            (a, _legPoints(a) ?? s.edgePoints(from.position, to.position))
          else
            (a, const <LatLng>[])
        else
          (a, const <LatLng>[]),
    ];
    // several tours on one piece of road (the way out of the depot): their lines side by side there - a tour that
    // drives a road there and back stays one line
    String seg(LatLng p, LatLng q) {
      String key(LatLng x) => '${x.latitude.toStringAsFixed(5)},${x.longitude.toStringAsFixed(5)}';
      final a = key(p), b = key(q);
      return a.compareTo(b) < 0 ? '$a|$b' : '$b|$a';
    }

    final toursOfSeg = <String, Set<int>>{};
    if (tours > 1) {
      for (final (a, pts) in points) {
        if (a['route'] case final int r) {
          for (var k = 0; k + 1 < pts.length; k++) {
            toursOfSeg.putIfAbsent(seg(pts[k], pts[k + 1]), () => {}).add(r);
          }
        }
      }
    }
    List<double> offsets(Map<String, dynamic> a, List<LatLng> pts) => [
      for (var k = 0; k + 1 < pts.length; k++)
        () {
          final shared = toursOfSeg[seg(pts[k], pts[k + 1])];
          if (shared == null || shared.length < 2) return 0.0;
          final order = shared.toList()..sort();
          return (order.indexOf(a['route'] as int) - (order.length - 1) / 2) * 4.5;
        }(),
    ];
    final flows = [
      for (final (i, (a, pts)) in points.indexed)
        if (pts.isNotEmpty)
          (
            index: i,
            points: pts,
            // quantity - the number of the section of a tour
            label: a['leg'] != null ? '${a['leg']}' : s.strings.number(a['flow'] as num),
            // the section or its whole tour (overview)
            selected:
                i == s.selectedFlow ||
                (s.selectedRoute != null && a['route'] == s.selectedRoute) ||
                s.touchesHighlighted(a),
            repeated: a['passes'] != null,
            offsets: offsets(a, pts),
            color: tours > 1 ? Ui.routeColors[(a['route'] as int) % Ui.routeColors.length] : Ui.accent,
          ),
    ];
    return [...flows.where((f) => !f.selected), ...flows.where((f) => f.selected)];
  }

  /// set and maximal covering with distances: the radius around every candidate - with a solution around the open
  /// ones. On the roads the radius is a distance along them, the circle shows it as the crow flies.
  List<CircleMarker> _coverCircles() {
    final spec = s.spec;
    final p = s.problem?.parameters ?? const <String, dynamic>{};
    if (spec == null || !const ['scp', 'mcp'].contains(spec.type)) return const [];
    final radius = p['radius'];
    if (radius is! num || radius <= 0 || (p['matrixMode'] ?? 'distances') != 'distances') return const [];
    // beeline: the distance is the great-circle distance times the detour factor - the circle that radius / factor
    // shows exactly the customers within the radius; on the roads it is only a guide (the legend says so)
    final detour = s.scenario.usesRoads ? 1.0 : ((s.scenario.matrix['detourFactor'] as num?)?.toDouble() ?? 1.0);
    final meters = radius * (s.scenario.units['distance'] == 'm' ? 1 : 1000) / detour;
    final open = _showSolution ? s.openNodes : const <String, bool>{};
    final candidates = spec.nodeRole(spec.roles.first, p);
    return [
      for (final n in s.scenario.nodes)
        if (n.active && n.roles.contains(candidates) && (open.isEmpty || open[n.id] == true))
          CircleMarker(
            point: n.position,
            radius: meters.toDouble(),
            useRadiusInMeter: true,
            color: Ui.candidate.withValues(alpha: open.isEmpty ? 0.04 : 0.10),
            borderColor: Ui.candidate.withValues(alpha: open.isEmpty ? 0.35 : 0.7),
            borderStrokeWidth: 1.5,
          ),
    ];
  }

  /// pickup and delivery: a dashed line from every pickup to its delivery node - fainter with a solution
  List<Polyline> _requestLines() {
    final pickup = s.spec!.nodeRole(s.spec!.roles[1], s.problem?.parameters ?? const {});
    final faint = _showSolution && s.solution != null;
    return [
      for (final n in s.scenario.nodes)
        if (n.active && n.roles.contains(pickup))
          if (s.scenario.node('${n['deliveryTo']}') case final Node d when d.active)
            Polyline(
              points: [n.position, d.position],
              color: Ui.pickupDark.withValues(alpha: faint ? 0.35 : 0.8),
              strokeWidth: 1.5,
              pattern: StrokePattern.dashed(segments: const [6, 5]),
            ),
    ];
  }

  /// a section of a tour over the shortest way in the network: along the nodes of its way - null without one
  List<LatLng>? _legPoints(Map<String, dynamic> a) {
    final path = (a['path'] as List?)?.cast<String>();
    if (path == null || path.length < 3) return null;
    final nodes = [for (final id in path) s.scenario.node(id)];
    if (nodes.any((n) => n == null)) return null;
    return [
      for (var k = 1; k < nodes.length; k++)
        ...s.edgePoints(nodes[k - 1]!.position, nodes[k]!.position).skip(k == 1 ? 0 : 1),
    ];
  }

  /// the points of a line moved by [px] pixels to its right - lines of several tours on one edge side by side
  static List<LatLng> _beside(MapCamera camera, List<LatLng> points, double px) {
    if (px == 0 || points.length < 2) return points;
    final screen = [for (final p in points) camera.latLngToScreenOffset(p)];
    return [
      for (var i = 0; i < screen.length; i++)
        () {
          final d = screen[i == screen.length - 1 ? i : i + 1] - screen[i == 0 ? 0 : i - 1];
          final length = d.distance;
          if (length == 0) return points[i];
          return camera.screenOffsetToLatLng(screen[i] + Offset(-d.dy, d.dx) / length * px);
        }(),
    ];
  }

  List<Polyline<int>> _solutionLines(MapCamera camera) {
    final stale = s.solutionIsStale;
    // the pieces of a line with the same offset - shared parts of the road beside each other
    Iterable<List<LatLng>> parts(_Flow f) sync* {
      var start = 0;
      for (var k = 1; k <= f.offsets.length; k++) {
        if (k == f.offsets.length || f.offsets[k] != f.offsets[start]) {
          yield _beside(camera, f.points.sublist(start, k + 1), f.offsets[start]);
          start = k;
        }
      }
      if (f.offsets.isEmpty) yield f.points;
    }

    return [
      for (final f in _flows())
        for (final points in parts(f)) ...[
          Polyline(
            hitValue: f.index,
            points: points,
            // a stale solution pale blue, the network light grey - all solid, dashes merge where lines overlap
            color: f.selected ? Ui.highlightMap : (stale ? f.color.withValues(alpha: 0.4) : f.color),
            strokeWidth: f.repeated ? 8 : (f.selected ? 6 : 3.5),
            strokeCap: StrokeCap.round,
            strokeJoin: StrokeJoin.round,
          ),
          // an edge traversed more than once: a double line - white in the middle
          if (f.repeated)
            Polyline(
              hitValue: f.index,
              points: points,
              color: Colors.white,
              strokeWidth: 3,
              strokeCap: StrokeCap.round,
              strokeJoin: StrokeJoin.round,
            ),
        ],
    ];
  }

  /// labels of the map in the order of their priority - those that would overlap are left out (_LabelLayer):
  /// the selected node, the selected connection, the quantities of the solution, the nodes of the problem, the rest
  List<_Label> _labels() {
    final nodes = s.scenario.nodes;
    final selected = nodes.where((n) => n.id == s.selectedNode);
    final flows = _showSolution ? _flows() : const <_Flow>[];
    _Label flowLabel(_Flow f) => _Label(
      _Label.at(f.points, 0.5),
      along: [
        for (final t in const [0.35, 0.65, 0.25, 0.75, 0.15, 0.85]) _Label.at(f.points, t),
      ],
      f.label,
      const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, fontFeatures: Ui.tabular),
      centered: true,
      color: f.selected ? Ui.highlight : (f.color == Ui.accent ? Ui.accentDark : f.color),
      border: f.selected ? Ui.highlightMap : (s.solutionIsStale ? Ui.textSecondary : f.color),
      borderWidth: f.selected ? 2 : 1,
    );
    _Label nodeLabel(Node n) => _Label(
      n.position,
      n.name,
      const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
      color: s.isRelevant(n) ? Ui.text : Ui.textSecondary,
    );
    return [
      for (final n in selected) nodeLabel(n),
      for (final f in flows.where((f) => f.selected)) flowLabel(f),
      for (final f in flows.where((f) => !f.selected)) flowLabel(f),
      for (final n in nodes.where((n) => n.id != s.selectedNode && s.isRelevant(n))) nodeLabel(n),
      for (final n in nodes.where((n) => n.id != s.selectedNode && !s.isRelevant(n))) nodeLabel(n),
      if (_showSolution)
        for (final MapEntry(:key, :value) in s.foundLocations.entries)
          _Label(
            value,
            s.nameOf(key),
            const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            color: Ui.candidateDark,
          ),
    ];
  }

  Marker _symbol(Node n) {
    // the start of the edge being drawn is marked like the selection
    final selected = s.drawingEdge ? n.id == s.edgeStart : n.id == s.selectedNode;
    // shape by the roles in the problem - a depot is no supplier of a tpp
    final roles = s.symbolRoles(n);
    final relevant = s.isRelevant(n);
    // with a solution: how far the supply is shipped / the demand is met
    final use = _analysis?.use(n.id);
    // one language of symbols for all problems: square - source or start, ring - destination or demand, diamond -
    // location, small dot - transit; the colour by the role, pale without a role in the problem
    final kind = _markOf(roles);
    final role = switch (kind) {
      _Mark.source => 'supplier',
      _Mark.pickup => 'pickup',
      _Mark.sink => 'customer',
      _Mark.location => 'candidate',
      _Mark.transit => 'transit',
    };
    final (fill, line) = relevant ? Ui.roleColors(role) : (Ui.pale, Ui.pale);
    // location problems: candidate open or closed in the solution
    final open = _showSolution ? s.openNodes[n.id] : null;
    // a candidate at the place of another node or a customer itself: larger - a frame around its symbol
    final shared =
        kind == _Mark.location &&
        (roles.contains('customer') ||
            s.scenario.nodes.any(
              (o) =>
                  o.id != n.id &&
                  !o.roles.contains('candidate') &&
                  (o.position.latitude - n.position.latitude).abs() < 1e-5 &&
                  (o.position.longitude - n.position.longitude).abs() < 1e-5,
            ));
    // network flows: the flow through a transshipment node and its utilization
    // a transshipment node of a network flow: a diamond filled up to its utilization - the other nodes of a network
    // (shortest path, postman) small dots in the petrol of the edges
    final hub = kind == _Mark.transit && relevant && s.isTransit(n);
    final transit = _showSolution && hub ? _transitUse(n.id) : null;
    // location problems: a customer served (filled) or not (empty, orange ring) - as the demand met of the others
    final served = _showSolution && kind == _Mark.sink && relevant ? s.customerServed(n.id) : null;
    final Widget shape = switch (kind) {
      // level from the bottom - full: everything shipped, empty: not used
      _Mark.source when use != null => Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(
          color: Ui.surface,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: use.unused ? Ui.pale : line, width: 2),
          boxShadow: _halo(18),
        ),
        alignment: Alignment.bottomCenter,
        child: FractionallySizedBox(
          heightFactor: use.share ?? 1,
          widthFactor: 1,
          child: ColoredBox(color: fill),
        ),
      ),
      // pie of the demand met - an orange ring if it is not met completely
      _Mark.sink when use != null => DecoratedBox(
        decoration: BoxDecoration(shape: BoxShape.circle, boxShadow: _halo(19)),
        child: CustomPaint(
          size: const Size(19, 19),
          painter: _PiePainter(
            share: use.share ?? 1,
            fill: fill,
            ring: use.notFull ? Ui.warning : line,
            ringWidth: use.notFull ? 3 : 2.5,
          ),
        ),
      ),
      _Mark.sink when served != null => DecoratedBox(
        decoration: BoxDecoration(shape: BoxShape.circle, boxShadow: _halo(19)),
        child: CustomPaint(
          size: const Size(19, 19),
          painter: _PiePainter(
            share: served ? 1 : 0,
            fill: fill,
            ring: served ? line : Ui.warning,
            ringWidth: served ? 2.5 : 3,
          ),
        ),
      ),
      // a transshipment node: filled from the bottom up to its utilization (flow / capacity) - orange outline if
      // full, pale if nothing flows through it; without a capacity filled if something flows; without solution full
      _Mark.transit when hub => CustomPaint(
        size: const Size(26, 26),
        painter: _DiamondPainter(
          share: transit == null ? 1 : (transit.utilization?.clamp(0, 1).toDouble() ?? (transit.flow > 0 ? 1 : 0)),
          fill: fill,
          line: transit == null
              ? line
              : transit.flow <= 0
              ? Ui.pale
              : ((transit.utilization ?? 0) >= 0.999 ? Ui.warning : line),
        ),
      ),
      _Mark.transit when relevant => _markShape(kind, Ui.network, Ui.networkSelected, size: 18),
      _ => _markShape(
        kind,
        fill,
        line,
        size: shared ? 24 : 18,
        // a location: filled if open in the solution, pale if closed
        filled: kind != _Mark.location || open == true,
        faded: open == false,
      ),
    };
    return Marker(
      point: n.position,
      width: Ui.minTarget,
      height: Ui.minTarget,
      child: Semantics(
        button: true,
        selected: selected,
        label: n.name,
        child: Tooltip(
          // as the hover card of the edges: name bold, values below
          richMessage: TextSpan(
            children: [
              TextSpan(
                text: n.name,
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Ui.text),
              ),
              // the data of the node in the problem: demand, service time, time window, ...
              for (final (f, v) in s.nodeData(n))
                TextSpan(
                  text: '\n${s.strings(f.label).replaceAll(RegExp(r'\s*\(.*\)'), '')}: $v',
                  style: const TextStyle(fontSize: 12, color: Ui.textSecondary),
                ),
              if (use != null)
                TextSpan(
                  text: '\n${_useInfo(use)}',
                  style: const TextStyle(fontSize: 12, color: Ui.textMuted),
                ),
              if (served != null && use == null)
                TextSpan(
                  text:
                      '\n${served ? s.strings('ui.sol.servedBy', {
                              'nodes': {for (final a in s.connections)
                                if (a['to'] == n.id) s.nameOf('${a['from']}')}.join(', '),
                            }) : s.strings('ui.sol.notServed')}',
                  style: TextStyle(fontSize: 12, color: served ? Ui.textMuted : Ui.warning),
                ),
              if (transit != null)
                TextSpan(
                  text:
                      '\n${s.strings('ui.sol.throughput')}: ${s.strings.number(transit.flow)}'
                      '${transit.utilization != null ? ' (${s.strings.number(transit.utilization! * 100, decimals: 0)} %)' : ''}',
                  style: const TextStyle(fontSize: 12, color: Ui.textMuted),
                ),
            ],
          ),
          waitDuration: const Duration(milliseconds: 300),
          child: GestureDetector(
            onTap: () {
              if (s.tapNode(n.id) case final String problem) showNote(context, s.strings(problem));
            },
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: selected
                      ? BoxDecoration(
                          border: Border.all(color: Ui.accent, width: 3),
                          borderRadius: BorderRadius.circular(6),
                        )
                      : null,
                  child: use != null && use.multipleReceiver
                      // served by several suppliers: their number
                      ? Stack(
                          clipBehavior: Clip.none,
                          children: [
                            shape,
                            Positioned(right: -9, top: -9, child: _badge(use.partners.length)),
                          ],
                        )
                      : shape,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// network flows: flow through a transshipment node and its utilization (null without a capacity)
  ({num flow, double? utilization})? _transitUse(String id) {
    // only network flows have flows through their nodes - not the other nodes of a shortest way or a postman tour
    final nodes = s.solution?.results?['nodes'];
    if (s.spec?.group != ModuleGroup.network || nodes is! Map || nodes.isEmpty) return null;
    if (const ['shortestpath', 'cpp'].contains(s.spec?.type)) return null;
    final r = nodes[id];
    if (r is! Map) return (flow: 0, utilization: null);
    final f = r['flow'];
    final flow = f is num ? f : (f is List ? f.fold<num>(0, (a, b) => a + (b as num)) : 0);
    return (flow: flow, utilization: (r['utilization'] as num?)?.toDouble());
  }

  /// hover of a location found (continuous location): name, coordinates, customers and quantity
  TextSpan _foundInfo(String id, LatLng p) {
    final t = s.strings;
    final r = ((s.solution?.results?['nodes'] as Map?) ?? const {})[id] as Map? ?? const {};
    return TextSpan(
      children: [
        TextSpan(
          text: s.nameOf(id),
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Ui.text),
        ),
        TextSpan(
          text:
              '\n${t.fixed(p.latitude, 5)} / ${t.fixed(p.longitude, 5)}'
              '\n${t('ui.sol.customers')}: ${r['nrOfAssigned'] ?? 0} · ${t('ui.sol.amount')}: ${t.number(r['load'] as num? ?? 0)}'
              '${r['utilization'] is num ? ' (${t.number((r['utilization'] as num) * 100, decimals: 0)} %)' : ''}',
          style: const TextStyle(fontSize: 12, color: Ui.textSecondary),
        ),
      ],
    );
  }

  Widget _badge(int n) => Container(
    width: 15,
    height: 15,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: Ui.accent,
      shape: BoxShape.circle,
      border: Border.all(color: Colors.white, width: 1.5),
    ),
    child: Text(
      '$n',
      style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: Colors.white, height: 1),
    ),
  );

  /// e.g. "demand 120 · received 75 (63 %) · from Werk Ludwigsfelde 75"
  String _useInfo(NodeUse u) {
    final t = s.strings;
    final used = u.utilization == null
        ? ''
        : ' · ${t('ui.sol.utilization')} ${t.number(u.utilization! * 100, decimals: 0)} % '
              '${t('ui.sol.ofCapacity', {'capacity': t.number(u.capacity ?? 0)})}';
    if (u.through) return '${t('ui.sol.throughput')} ${t.number(u.actual)}$used';
    final target = u.target == null
        ? ''
        : '${t(u.role == 'candidate' ? 'field.capacity' : (u.sends ? 'field.supply' : 'field.demand'))} '
              '${t.number(u.target!)} · ';
    final share = u.share == null ? '' : ' (${t.number(u.share! * 100, decimals: 0)} %)';
    final partners = u.partners.map((p) => '${_name(p.$1)} ${t.number(p.$2)}').join(', ');
    return '$target${t(u.sends ? 'ui.sol.shipped' : 'ui.sol.received')} ${t.number(u.actual)}$share'
        '${partners.isEmpty ? '' : ' · ${t(u.sends ? 'ui.sol.toPartners' : 'ui.sol.fromPartners')} $partners'}$used';
  }

  //*********** edges under the mouse ************

  /// layer whose lines react to the mouse: the pointer becomes a hand, a tap selects the line
  Widget _hitLayer(Widget layer, LayerHitNotifier<int> hit, void Function(int) select) => MouseRegion(
    cursor: SystemMouseCursors.click,
    hitTestBehavior: HitTestBehavior.deferToChild, // only over a line - the map stays movable
    onExit: (_) => hit.value = null,
    child: GestureDetector(
      behavior: HitTestBehavior.deferToChild,
      onTap: () {
        final h = hit.value;
        if (h != null && h.hitValues.isNotEmpty) select(h.hitValues.first);
      },
      child: layer,
    ),
  );

  /// card at the mouse with the line under it - a connection of the solution has priority over an edge
  Widget _hoverCard() => ValueListenableBuilder(
    valueListenable: _flowHit,
    builder: (context, flowHit, _) => ValueListenableBuilder(
      valueListenable: _edgeHit,
      builder: (context, edgeHit, _) {
        final hit = flowHit ?? edgeHit;
        if (hit == null || hit.hitValues.isEmpty) return const SizedBox.shrink();
        final lines = flowHit != null ? _flowInfo(hit.hitValues.first) : _edgeInfo(hit.hitValues.first);
        if (lines == null) return const SizedBox.shrink();
        return Positioned(
          left: hit.point.dx + 14,
          top: hit.point.dy + 14,
          child: IgnorePointer(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 320),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Ui.surface,
                borderRadius: BorderRadius.circular(Ui.radius),
                border: Border.all(color: Ui.border),
                boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 8, offset: Offset(0, 2))],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(lines.$1, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  if (lines.$2.isNotEmpty)
                    Text(
                      lines.$2,
                      style: const TextStyle(fontSize: 12, color: Ui.textMuted, fontFeatures: Ui.tabular),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );

  String _name(String id) => s.scenario.node(id)?.name ?? id;

  /// title and values of a connection of the solution
  (String, String)? _flowInfo(int i) {
    final list = s.connections;
    if (i >= list.length) return null;
    final a = list[i];
    final t = s.strings;
    if (a['leg'] case final int leg) {
      // section of a tour
      return (
        '$leg. ${_name('${a['from']}')} → ${_name('${a['to']}')}',
        [
          if (a['value'] is num) s.valueText(a['value'] as num),
          s.via(a),
          if (a['passes'] != null) t('ui.sol.passOf', {'pass': a['pass'], 'passes': a['passes']}),
          // vehicle routing: quantity, arrival and waiting at the end of the section
          if ((a['amount'] as num? ?? 0) > 0) '${t('ui.sol.amount')} ${t.number(a['amount'] as num)}',
          if (a['arrival'] is num) '${t('ui.sol.arrival')} ${s.clock.format(a['arrival'] as num)}',
          if ((a['waiting'] as num? ?? 0) > 0.5) '${t('ui.sol.waiting')} ${s.clock.duration(a['waiting'] as num)}',
        ].where((x) => x.isNotEmpty).join(' · '),
      );
    }
    final flow = a['flow'] as num, rate = a['rate'] as num?;
    final split = s.split(a);
    return (
      '${_name('${a['from']}')} → ${_name('${a['to']}')}',
      [
        '${t('result.flow')} ${t.number(flow)}',
        if (rate != null) '${s.rateLabels.$1} ${t.fixed(rate, 2)}',
        if (rate != null) '${s.rateLabels.$2} ${t.fixed(flow * rate, 2)}',
        if (split.isNotEmpty) split,
        if (a['utilization'] case final num u)
          '${t('ui.sol.utilization')} ${t.number(u * 100, decimals: 0)} %'
              '${a['capacity'] is num ? ' ${t('ui.sol.ofCapacity', {'capacity': t.number(a['capacity'] as num)})}' : ''}',
      ].join(' · '),
    );
  }

  /// title and values of an edge of the network - with the quantity of the solution if it is used
  (String, String)? _edgeInfo(int i) {
    final net = s.network;
    if (net == null || i >= net.edges.length) return null;
    final e = net.edges[i];
    final t = s.strings;
    String value(Object? v) => s.fieldText(v) ?? '–';
    final flows = s.connections;
    final used = flows.where(
      (a) => (a['from'] == e.from && a['to'] == e.to) || (!e.directedIn(net) && a['from'] == e.to && a['to'] == e.from),
    );
    return (
      '${_name(e.from)} ${e.arrowIn(net)} ${_name(e.to)}',
      [
        for (final f in s.spec?.visibleEdgeFields(s.problem?.parameters ?? const {}) ?? const <FieldSpec>[])
          '${t(f.label)} ${value(e[f.key])}',
        if (used.isNotEmpty && used.first['flow'] is num) '${t('result.flow')} ${t.number(used.first['flow'] as num)}',
        if (used.isNotEmpty && used.first['leg'] != null) '${t('ui.sol.leg')} ${used.first['leg']}',
      ].join(' · '),
    );
  }

  //*********** controls ************

  Widget _panel(Widget child) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    decoration: BoxDecoration(
      color: Ui.surface,
      border: Border.all(color: Ui.border),
      borderRadius: BorderRadius.circular(Ui.radius),
    ),
    child: child,
  );

  /// layers: a small button, the switches open on a click
  Widget _layers() {
    final t = s.strings;
    if (!_layersOpen) {
      return Container(
        decoration: BoxDecoration(
          color: Ui.surface,
          border: Border.all(color: Ui.border),
          borderRadius: BorderRadius.circular(Ui.radius),
        ),
        child: _mapButton(Icons.layers_outlined, t('ui.layers'), () => setState(() => _layersOpen = true)),
      );
    }
    Widget check(String label, bool v, ValueChanged<bool> on) => InkWell(
      onTap: () => on(!v),
      child: SizedBox(
        height: 32,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Checkbox(
              value: v,
              onChanged: (x) => on(x ?? false),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            Text(label, style: const TextStyle(fontSize: 13)),
          ],
        ),
      ),
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 2, 2, 4),
      decoration: BoxDecoration(
        color: Ui.surface,
        border: Border.all(color: Ui.border),
        borderRadius: BorderRadius.circular(Ui.radius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(width: 8),
              Text(t('ui.layers').toUpperCase(), style: Ui.sectionLabel),
              const SizedBox(width: 24),
              IconButton(
                tooltip: t('ui.close'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close, size: 16),
                onPressed: () => setState(() => _layersOpen = false),
              ),
            ],
          ),
          check(t('ui.layer.solution'), _showSolution, (v) => setState(() => _showSolution = v)),
          check(t('ui.layer.labels'), _showLabels, (v) => setState(() => _showLabels = v)),
          if (s.problem?.network != null)
            check(t('ui.layer.network'), _showNetwork, (v) => setState(() => _showNetwork = v)),
          if (_coverCircles().isNotEmpty) check(t('ui.layer.cover'), _showCover, (v) => setState(() => _showCover = v)),
        ],
      ),
    );
  }

  /// slim legend at the bottom: colours of the roles, course of the edges, roads being loaded or missing
  Widget _legend() {
    final t = s.strings;
    // a tsp: start and stops
    final tsp = s.spec?.allNodes == true || s.spec?.type == 'shortestpath' || s.spec?.type == 'cpp';
    final roles = tsp
        ? (s.spec?.type == 'cpp' ? const ['supplier'] : const ['supplier', 'customer'])
        : s.problemRoles.where(
            (r) => const ['supplier', 'depot', 'candidate', 'customer', 'pickup', 'delivery'].contains(r),
          );
    // the tours of the vehicles (vrp)
    final tours = _showSolution ? s.routeNames : const <String>[];
    Widget item(Widget mark, String text, {Color color = Ui.textMuted}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        mark,
        const SizedBox(width: 5),
        Text(text, style: TextStyle(fontSize: 11.5, color: color)),
      ],
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Ui.surface.withValues(alpha: 0.92),
        border: Border.all(color: Ui.border),
        borderRadius: BorderRadius.circular(Ui.radius),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final role in roles)
            item(
              _markShape(
                _markOf([role]),
                Ui.roleColors(role == 'depot' ? 'supplier' : role).$1,
                Ui.roleColors(role == 'depot' ? 'supplier' : role).$2,
                size: 10,
                // candidates as before solving: outlined
                filled: role != 'candidate',
              ),
              tsp
                  ? t(
                      role == 'supplier'
                          ? 'ui.tsp.start'
                          : (s.spec?.type == 'shortestpath' ? 'ui.tsp.end' : 'ui.tsp.stops'),
                    )
                  : t('role.$role.plural'),
            ),
          // nodes without a role of the problem in its network: grey dots - transshipment nodes of a flow, the
          // other nodes of the network of a shortest path
          if (s.scenario.nodes.any((n) => s.isRelevant(n) && s.symbolRoles(n).isEmpty))
            const ['shortestpath', 'cpp'].contains(s.spec?.type)
                ? item(_markShape(_Mark.transit, Ui.network, Ui.networkSelected, size: 10), t('ui.legend.networkNodes'))
                : item(
                    CustomPaint(
                      size: const Size(12, 12),
                      painter: _DiamondPainter(share: 1, fill: Ui.transit, line: Ui.transitDark),
                    ),
                    t('role.transit.plural'),
                  ),
          // continuous location: the locations found
          if (_showSolution && s.foundLocations.isNotEmpty)
            item(_markShape(_Mark.location, Ui.candidate, Ui.candidateDark, size: 10), t('ui.sol.locations')),
          if (tours.length > 1)
            for (final (i, name) in tours.indexed)
              item(
                Container(
                  width: 14,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Ui.routeColors[i % Ui.routeColors.length],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                name,
              ),
          if (_showSolution && s.connections.any((c) => c['passes'] != null))
            item(
              Container(
                width: 20,
                height: 8,
                decoration: BoxDecoration(color: Ui.accent, borderRadius: BorderRadius.circular(4)),
                alignment: Alignment.center,
                child: Container(height: 3, color: Colors.white),
              ),
              t('ui.sol.repeated'),
            ),
          item(
            CustomPaint(size: const Size(18, 9), painter: _EdgeIcon(s.scenario.usesRoads)),
            t(s.scenario.usesRoads ? 'ui.edges.osm' : 'ui.edges.beeline'),
          ),
          // coverings on the roads: the circle as the crow flies only a guide
          if (_showCover && s.scenario.usesRoads && _coverCircles().isNotEmpty)
            item(
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: Ui.candidate.withValues(alpha: 0.7), width: 1.5),
                ),
              ),
              t('ui.legend.coverRoads'),
            ),
          if (s.scenario.usesRoads && s.routesLoading > 0)
            item(
              const SizedBox(width: 9, height: 9, child: CircularProgressIndicator(strokeWidth: 1.5)),
              t('ui.routes.loading', {'n': s.routesLoading}),
            ),
          if (s.scenario.usesRoads && s.routesMissing > 0)
            InkWell(
              onTap: s.retryRoutes,
              child: item(
                const Icon(Icons.refresh, size: 12, color: Ui.warning),
                '${t('ui.routes.missing', {'n': s.routesMissing})} · ${t('ui.routes.retry')}',
                color: Ui.warning,
              ),
            ),
        ],
      ),
    );
  }

  /// all buttons on the map have one size - in their groups with a frame (tools, layers, zoom)
  static const _buttonSize = 40.0;

  Widget _mapButton(IconData icon, String tooltip, VoidCallback onPressed) => Tooltip(
    message: tooltip,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(Ui.radius),
        onTap: onPressed,
        child: SizedBox(
          width: _buttonSize,
          height: _buttonSize,
          child: Icon(icon, size: 20, color: Ui.text),
        ),
      ),
    ),
  );

  Widget _zoom() {
    void zoom(double d) => _map.move(_map.camera.center, _map.camera.zoom + d);
    return Container(
      decoration: BoxDecoration(
        color: Ui.surface,
        border: Border.all(color: Ui.border),
        borderRadius: BorderRadius.circular(Ui.radius),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _mapButton(Icons.center_focus_strong_outlined, s.strings('ui.map.fitProblem'), _fitProblem),
          const SizedBox(width: _buttonSize, child: Divider(height: 1)),
          _mapButton(Icons.add, s.strings('ui.map.zoomIn'), () => zoom(1)),
          const SizedBox(width: _buttonSize, child: Divider(height: 1)),
          _mapButton(Icons.remove, s.strings('ui.map.zoomOut'), () => zoom(-1)),
        ],
      ),
    );
  }
}

/// small line of the legend - bent for roads, straight for the straight line
class _EdgeIcon extends CustomPainter {
  final bool roads;
  _EdgeIcon(this.roads);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Ui
          .network // as the edges on the map
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;
    final path = Path();
    if (roads) {
      path
        ..moveTo(1, 7)
        ..lineTo(7, 2)
        ..lineTo(14, 8)
        ..lineTo(21, 3);
    } else {
      path
        ..moveTo(1, 5)
        ..lineTo(21, 5);
    }
    canvas.drawPath(path, p);
  }

  @override
  bool shouldRepaint(_EdgeIcon old) => old.roads != roads;
}

/// label of the map - the name of a node (right of it) or a quantity of the solution (centred on the connection)
class _Label {
  final LatLng point;
  final String text;
  final TextStyle style;
  final bool centered;
  final Color color;
  final Color? border;
  final double borderWidth;
  final List<LatLng> along; // other points for the label if its point is taken - along a connection

  const _Label(
    this.point,
    this.text,
    this.style, {
    this.centered = false,
    required this.color,
    this.border,
    this.borderWidth = 1,
    this.along = const [],
  });

  /// point at [t] (0 .. 1) of the length of a line - for the labels of the connections
  static LatLng at(List<LatLng> points, double t) {
    if (points.length < 2) return points.first;
    final lengths = [
      for (var i = 1; i < points.length; i++)
        math.sqrt(
          math.pow(points[i].latitude - points[i - 1].latitude, 2) +
              math.pow(points[i].longitude - points[i - 1].longitude, 2),
        ),
    ];
    var rest = t * lengths.fold<double>(0, (a, b) => a + b);
    for (var i = 0; i < lengths.length; i++) {
      if (rest <= lengths[i] || i == lengths.length - 1) {
        final f = lengths[i] == 0 ? 0.0 : (rest / lengths[i]).clamp(0.0, 1.0);
        final a = points[i], b = points[i + 1];
        return LatLng(a.latitude + f * (b.latitude - a.latitude), a.longitude + f * (b.longitude - a.longitude));
      }
      rest -= lengths[i];
    }
    return points.last;
  }

  static const _padding = EdgeInsets.symmetric(horizontal: 6, vertical: 2);
  static const _gap = 14.0; // between the node and its name
  static final _sizes = <String, Size>{};

  /// size of the label with its padding and border - measured with the text style the label is shown with
  Size size(TextStyle base, TextScaler scaler) =>
      _sizes.putIfAbsent('${base.fontFamily}|${scaler.scale(10)}|${style.fontSize}|$text', () {
        final p = TextPainter(
          text: TextSpan(text: text, style: base.merge(style)),
          textDirection: TextDirection.ltr,
          textScaler: scaler,
          maxLines: 1,
        )..layout(maxWidth: 220);
        final b = border == null ? 0.0 : 2 * borderWidth;
        return Size(
          (p.width + _padding.horizontal + b).ceilToDouble(),
          (p.height + _padding.vertical + b).ceilToDouble(),
        );
      });

  /// places of the label around its point: a quantity centred, a name right, left, above or below its node
  List<Alignment> get places => centered
      ? const [Alignment.center]
      : const [Alignment.centerRight, Alignment.centerLeft, Alignment.topCenter, Alignment.bottomCenter];

  static const _gapV = 10.0; // between the node and a name above or below it

  /// place on the screen for the point of the label on the screen and one of [places]
  Rect rect(Offset at, Size size, Alignment place) => switch (place) {
    Alignment.centerRight => Rect.fromLTWH(at.dx + _gap, at.dy - size.height / 2, size.width, size.height),
    Alignment.centerLeft => Rect.fromLTWH(at.dx - _gap - size.width, at.dy - size.height / 2, size.width, size.height),
    Alignment.topCenter => Rect.fromLTWH(at.dx - size.width / 2, at.dy - _gapV - size.height, size.width, size.height),
    Alignment.bottomCenter => Rect.fromLTWH(at.dx - size.width / 2, at.dy + _gapV, size.width, size.height),
    _ => Rect.fromCenter(center: at, width: size.width, height: size.height),
  };

  /// marker for [place] - the alignment of flutter_map puts the whole widget on that side of the point
  Marker marker(Size size, Alignment place, [LatLng? at]) => Marker(
    point: at ?? point,
    width: place.x == 0 ? size.width : size.width + _gap,
    height: place.y == 0 ? size.height : size.height + _gapV,
    alignment: place,
    child: IgnorePointer(
      child: Align(
        alignment: place,
        child: Container(
          width: size.width,
          height: size.height,
          alignment: Alignment.center,
          padding: _padding,
          decoration: BoxDecoration(
            color: border == null ? Ui.surface.withValues(alpha: 0.85) : Ui.surface,
            borderRadius: BorderRadius.circular(centered ? 9 : 4),
            border: border == null ? null : Border.all(color: border!, width: borderWidth),
          ),
          child: Text(
            text,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.clip,
            style: style.copyWith(color: color),
          ),
        ),
      ),
    ),
  );
}

/// Labels without overlaps: in the order of their priority, a label is shown only if it does not overlap a label
/// shown before or a node symbol - computed again with every move and zoom of the map.
class _LabelLayer extends StatelessWidget {
  final List<_Label> labels;
  final List<LatLng> obstacles; // the node symbols
  const _LabelLayer({required this.labels, required this.obstacles});

  static const _symbol = 9.0; // half the size of a node symbol

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context);
    final screen = Offset.zero & camera.nonRotatedSize;
    final symbols = [
      for (final p in obstacles)
        Rect.fromCenter(center: camera.latLngToScreenOffset(p), width: 2 * _symbol, height: 2 * _symbol),
    ];
    final base = DefaultTextStyle.of(context).style;
    final scaler = MediaQuery.textScalerOf(context);
    final placed = <Rect>[];
    final shown = <Marker>[];
    for (final l in labels) {
      final size = l.size(base, scaler);
      // the first free place around the point - a connection also tries other points along it
      search:
      for (final point in [l.point, ...l.along]) {
        final at = camera.latLngToScreenOffset(point);
        for (final place in l.places) {
          final r = l.rect(at, size, place);
          if (!screen.overlaps(r)) break; // outside - takes no room
          final area = r.deflate(1);
          if (placed.any(area.overlaps) || symbols.any(area.overlaps)) continue;
          placed.add(r);
          shown.add(l.marker(size, place, point));
          break search;
        }
      }
    }
    return MarkerLayer(markers: shown, rotate: false);
  }
}

typedef _Flow = ({
  int index,
  List<LatLng> points,
  String label,
  bool selected,
  bool repeated,
  Color color,
  List<double> offsets, // pixels beside the road per piece of the line - several tours on one road side by side
});

/// pie of a share inside a ring - a customer and the part of its demand that is met
class _PiePainter extends CustomPainter {
  final double share;
  final Color fill;
  final Color ring;
  final double ringWidth;
  _PiePainter({required this.share, required this.fill, required this.ring, required this.ringWidth});

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    canvas.drawCircle(c, r, Paint()..color = Ui.surface);
    if (share > 0) {
      canvas.drawArc(
        Rect.fromCircle(center: c, radius: r - ringWidth / 2),
        -1.5708, // from 12 o'clock
        share * 6.28319,
        true,
        Paint()..color = fill,
      );
    }
    canvas.drawCircle(
      c,
      r - ringWidth / 2,
      Paint()
        ..color = ring
        ..style = PaintingStyle.stroke
        ..strokeWidth = ringWidth,
    );
  }

  @override
  bool shouldRepaint(_PiePainter old) =>
      old.share != share || old.fill != fill || old.ring != ring || old.ringWidth != ringWidth;
}

/// a transshipment node: a diamond on white, filled from the bottom up to share, with its outline
class _DiamondPainter extends CustomPainter {
  final double share;
  final Color fill;
  final Color line;
  _DiamondPainter({required this.share, required this.fill, required this.line});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final stroke = w / 9;
    final d = Path()
      ..moveTo(w / 2, stroke / 2)
      ..lineTo(w - stroke / 2, h / 2)
      ..lineTo(w / 2, h - stroke / 2)
      ..lineTo(stroke / 2, h / 2)
      ..close();
    // white halo around it - visible on the map and the edges
    canvas.drawPath(
      d,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke + 3
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(d, Paint()..color = Ui.surface);
    if (share > 0) {
      canvas.save();
      canvas.clipPath(d);
      canvas.drawRect(Rect.fromLTRB(0, h * (1 - share), w, h), Paint()..color = fill);
      canvas.restore();
    }
    canvas.drawPath(
      d,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_DiamondPainter old) => old.share != share || old.fill != fill || old.line != line;
}

/// kinds of the symbols of the nodes - the same in every problem and in the legend
enum _Mark { source, pickup, sink, location, transit }

/// the kind of symbol of the roles of a node in the problem
// a candidate that is a customer too (location problems): the location - open or closed in the solution
_Mark _markOf(List<String> roles) => roles.contains('supplier') || roles.contains('depot')
    ? _Mark.source
    : roles.contains('pickup')
    ? _Mark.pickup
    : roles.contains('candidate')
    ? _Mark.location
    : roles.contains('customer') || roles.contains('delivery')
    ? _Mark.sink
    : _Mark.transit;

/// the symbol of a node: square (source, start, pickup), ring (destination, demand), diamond (location), small dot
/// (transit) - [size] the width of a square or ring
Widget _markShape(_Mark kind, Color fill, Color line, {double size = 16, bool filled = true, bool faded = false}) =>
    switch (kind) {
      _Mark.source || _Mark.pickup => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(size / 8),
          border: Border.all(color: line, width: size / 8),
          boxShadow: _halo(size),
        ),
      ),
      _Mark.sink => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: Ui.surface,
          shape: BoxShape.circle,
          border: Border.all(color: fill, width: size * 0.25),
          boxShadow: _halo(size),
        ),
      ),
      // the diagonal of the diamond about the width of the other symbols
      _Mark.location => Transform.rotate(
        angle: 0.785,
        child: Container(
          width: size * 0.82,
          height: size * 0.82,
          decoration: BoxDecoration(
            color: filled ? fill : Ui.surface,
            border: Border.all(color: faded ? Ui.pale : line, width: size * 0.2),
            boxShadow: _halo(size),
          ),
        ),
      ),
      _Mark.transit => Container(
        width: size * 0.8,
        height: size * 0.8,
        decoration: BoxDecoration(
          color: fill,
          shape: BoxShape.circle,
          border: Border.all(color: line, width: size / 9),
          boxShadow: _halo(size),
        ),
      ),
    };

/// a white halo and a soft shadow around a symbol - it stands out on the map tiles and on the lines
List<BoxShadow> _halo(double size, {bool spread = true}) => [
  if (spread) BoxShadow(color: Colors.white, spreadRadius: size / 12),
  BoxShadow(color: Colors.black.withValues(alpha: 0.28), blurRadius: size / 6, offset: Offset(0, size / 18)),
];
