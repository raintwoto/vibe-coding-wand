"""Launch via the macOS-authorized Python.app with the project's packages."""
import os
from pathlib import Path
import sys

if __name__ == "__main__":
    root = Path(__file__).resolve().parent
    os.chdir(root)
    packages = root.parent / ".venv/lib/python3.12/site-packages"
    sys.path.insert(1, str(packages))
    # The optional revival server starts a separate Python interpreter.
    os.environ["PYTHONPATH"] = str(packages)
    from main import main
    main()
