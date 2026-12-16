extends RefCounted
## Double-precision vector (GDScript floats are 64-bit; Vector3 is 32-bit on stock builds).

var x: float
var y: float
var z: float

func _init(px: float = 0.0, py: float = 0.0, pz: float = 0.0) -> void:
	x = px
	y = py
	z = pz

func add(other: RefCounted) -> RefCounted:
	var cls := get_script() as GDScript
	return cls.new(x + other.x, y + other.y, z + other.z)

func sub(other: RefCounted) -> RefCounted:
	var cls := get_script() as GDScript
	return cls.new(x - other.x, y - other.y, z - other.z)

func length() -> float:
	return sqrt(x * x + y * y + z * z)

func to_vector3() -> Vector3:
	return Vector3(x, y, z)
