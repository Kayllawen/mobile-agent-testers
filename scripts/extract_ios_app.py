"""Extract an iOS Simulator app archive without allowing filesystem escapes."""
import sys
import tarfile
from pathlib import Path, PurePosixPath


def extract(archive, destination):
    destination = Path(destination)
    if destination.exists() or destination.is_symlink():
        raise ValueError(f"destination already exists: {destination}")
    root = destination.resolve()

    def inside(path):
        resolved = path.resolve()
        return resolved == root or root in resolved.parents

    def check(member):
        name = PurePosixPath(member.name)
        target = root.joinpath(*name.parts)
        if name.is_absolute() or ".." in name.parts or not inside(target):
            raise ValueError(f"unsafe app archive member: {member.name}")
        if member.issym():
            link = PurePosixPath(member.linkname)
            safe = not link.is_absolute() and inside(target.parent / member.linkname)
        elif member.islnk():
            link = PurePosixPath(member.linkname)
            safe = not link.is_absolute() and inside(root / member.linkname)
        else:
            safe = member.isfile() or member.isdir()
        if not safe:
            raise ValueError(f"unsafe app archive member: {member.name}")

    with tarfile.open(archive, "r:gz") as bundle:
        members = bundle.getmembers()
        for member in members:
            check(member)
        destination.mkdir(parents=True)
        for member in members:
            check(member)  # catches paths routed through links extracted earlier
            bundle.extract(member, destination, set_attrs=False)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("Usage: python3 scripts/extract_ios_app.py <archive> <destination>")
    extract(sys.argv[1], sys.argv[2])
