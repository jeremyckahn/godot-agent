@tool
extends RefCounted
## Godot 3 class names and their Godot 4 replacements. Many models, small ones above all,
## still use the old names.

const NEW_NAMES := {
	"KinematicBody2D": "CharacterBody2D", "KinematicBody": "CharacterBody3D", "Spatial": "Node3D",
	"Sprite": "Sprite2D", "AnimatedSprite": "AnimatedSprite2D", "Position2D": "Marker2D",
	"Position3D": "Marker3D", "Particles2D": "GPUParticles2D", "Particles": "GPUParticles3D",
	"CPUParticles": "CPUParticles3D", "Camera": "Camera3D", "Area": "Area3D",
	"RigidBody": "RigidBody3D", "StaticBody": "StaticBody3D", "CollisionShape": "CollisionShape3D",
	"CollisionPolygon": "CollisionPolygon3D", "RayCast": "RayCast3D",
	"MeshInstance": "MeshInstance3D", "MultiMeshInstance": "MultiMeshInstance3D",
	"DirectionalLight": "DirectionalLight3D", "OmniLight": "OmniLight3D",
	"SpotLight": "SpotLight3D", "Path": "Path3D", "PathFollow": "PathFollow3D",
	"Skeleton": "Skeleton3D", "BoneAttachment": "BoneAttachment3D", "Listener": "AudioListener3D",
	"Listener2D": "AudioListener2D", "VisibilityNotifier2D": "VisibleOnScreenNotifier2D",
	"VisibilityNotifier": "VisibleOnScreenNotifier3D",
	"VisibilityEnabler2D": "VisibleOnScreenEnabler2D",
	"VisibilityEnabler": "VisibleOnScreenEnabler3D", "YSort": "Node2D", "ToolButton": "Button",
	"WindowDialog": "Window", "ViewportContainer": "SubViewportContainer",
	"NavigationPolygonInstance": "NavigationRegion2D",
	"NavigationMeshInstance": "NavigationRegion3D", "SpringArm": "SpringArm3D",
	"CSGBox": "CSGBox3D", "CSGSphere": "CSGSphere3D", "CSGCylinder": "CSGCylinder3D",
	"CSGMesh": "CSGMesh3D", "CSGCombiner": "CSGCombiner3D", "GIProbe": "VoxelGI",
	"BakedLightmap": "LightmapGI", "VehicleBody": "VehicleBody3D", "VehicleWheel": "VehicleWheel3D",
	"RemoteTransform": "RemoteTransform3D", "VideoPlayer": "VideoStreamPlayer",
	"CubeMesh": "BoxMesh", "SpatialMaterial": "StandardMaterial3D",
	"ParticlesMaterial": "ParticleProcessMaterial", "BoxShape": "BoxShape3D",
	"SphereShape": "SphereShape3D", "CapsuleShape": "CapsuleShape3D",
	"CylinderShape": "CylinderShape3D", "ConcavePolygonShape": "ConcavePolygonShape3D",
	"ConvexPolygonShape": "ConvexPolygonShape3D", "OpenSimplexNoise": "FastNoiseLite",
	"DynamicFont": "FontFile", "StreamTexture": "CompressedTexture2D",
	"GradientTexture": "GradientTexture1D", "ProceduralSky": "ProceduralSkyMaterial",
}


## Returns the current name of a class; names that are not outdated come back unchanged.
static func current(type: String) -> String:
	if ClassDB.class_exists(type):
		return type
	for entry in ProjectSettings.get_global_class_list():
		if entry["class"] == type:
			return type
	return NEW_NAMES.get(type, type)
