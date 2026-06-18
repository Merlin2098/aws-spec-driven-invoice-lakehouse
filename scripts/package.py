from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile


REPO_ROOT = Path(__file__).resolve().parents[1]
ARTIFACT_PATH = REPO_ROOT / "artifacts" / "data_platform_bundle.zip"
INCLUDE_DIRS = [REPO_ROOT / "src"]

# Lambda runtime target: Amazon Linux 2, x86_64, Python 3.12.
_LAMBDA_PLATFORM = "linux"
_LAMBDA_PYTHON_VERSION = "3.12"

# Explicit dependency list for the Lambda ZIP — intentionally separate from
# pyproject.toml to avoid coupling the project's dev/cloud extras to what ships
# to Lambda. Only packages the handler actually imports belong here.
_LAMBDA_REQUIREMENTS = REPO_ROOT / "src" / "requirements-lambda.txt"


def _lambda_packages() -> list[str]:
    """Read package names from src/requirements-lambda.txt."""
    packages = []
    for line in _LAMBDA_REQUIREMENTS.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            packages.append(line)
    return packages


def _install_dependencies(target_dir: Path) -> None:
    # uv pip install resolves the dependency graph for the target platform at
    # install time — no pre-generated lockfile needed. This avoids the problem
    # of a uv-exported requirements.txt carrying hashes pinned for the local
    # Python version/platform that have no matching wheel on manylinux+cp312.
    uv = shutil.which("uv") or "uv"
    packages = _lambda_packages()
    subprocess.run(
        [
            uv, "pip", "install",
            *packages,
            "--target", str(target_dir),
            "--python-platform", _LAMBDA_PLATFORM,
            "--python-version", _LAMBDA_PYTHON_VERSION,
            "--no-cache",
            "--quiet",
        ],
        cwd=REPO_ROOT,
        check=True,
    )


def build_bundle() -> Path:
    ARTIFACT_PATH.parent.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory() as tmp_str:
        deps_dir = Path(tmp_str)
        _install_dependencies(deps_dir)

        with ZipFile(ARTIFACT_PATH, "w", compression=ZIP_DEFLATED) as archive:
            # 1. Installed dependency wheels
            for file_path in sorted(deps_dir.rglob("*")):
                if file_path.is_dir():
                    continue
                if "__pycache__" in file_path.parts or file_path.suffix == ".pyc":
                    continue
                archive.write(file_path, file_path.relative_to(deps_dir))

            # 2. Application source
            for directory in INCLUDE_DIRS:
                for file_path in sorted(directory.rglob("*")):
                    if file_path.is_dir() and file_path.name == "__pycache__":
                        continue
                    if file_path.suffix == ".pyc":
                        continue
                    if "__pycache__" in file_path.parts:
                        continue
                    if file_path.is_file():
                        archive.write(file_path, file_path.relative_to(REPO_ROOT))

    return ARTIFACT_PATH


def clean_bundle() -> None:
    if ARTIFACT_PATH.exists():
        try:
            ARTIFACT_PATH.unlink()
        except PermissionError:
            print(
                f"Could not remove {ARTIFACT_PATH} because it is currently in use. Close any process using the bundle and retry.",
                file=sys.stderr,
            )


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Build or remove the deployment bundle."
    )
    parser.add_argument(
        "--clean", action="store_true", help="Remove the generated bundle."
    )
    args = parser.parse_args()

    if args.clean:
        clean_bundle()
        return

    artifact = build_bundle()
    print(artifact)


if __name__ == "__main__":
    main()
