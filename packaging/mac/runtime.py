import shutil, os, subprocess as sp, sys
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor

def run(*cmd):
    sp.run(cmd,check=True)

# App-native dictation streams PCM directly through BlackHole. No local
# transcription, model download or bundled video decoding is needed.
OMIT = ("av", "ctranslate2", "faster_whisper", "hf_xet", "huggingface_hub",
        "imageio_ffmpeg", "onnxruntime", "sherpa_onnx", "sherpa_onnx_core", "tokenizers")

def build(resources):
    py = Path('/Library/Frameworks/Python.framework/Versions/3.12')
    rt = resources/'runtime'
    lib = rt/'lib'
    stdlib = lib/'python3.12'
    if rt.exists():
        shutil.rmtree(rt)
    (rt/'bin').mkdir(parents=True)
    ignore = shutil.ignore_patterns('__pycache__','*.pyc','.DS_Store','test','tests','idlelib','ensurepip','site-packages','config-3.12-darwin','_tkinter.*','*.dll','pip','pip-*.dist-info','.git*')
    shutil.copytree(py/'lib/python3.12',stdlib,ignore=ignore)
    packages = Path('.venv/lib/python3.12/site-packages')
    def runtime_ignore(folder, names):
        excluded = set(ignore(folder, names))
        if Path(folder) == packages:
            excluded.update(n for n in names if n in OMIT or
                            (n.endswith('.dist-info') and n.split('-')[0] in OMIT))
        return excluded
    shutil.copytree(packages,stdlib/'site-packages',ignore=runtime_ignore)
    shutil.copy2(py/'Python',lib/'Python')
    for name in ['libcrypto.3.dylib','libssl.3.dylib','libncurses.6.dylib','libpanel.6.dylib']:
        shutil.copy2(py/'lib'/name,lib/name)
    exe = rt/'bin/WandBridge'
    run('clang','-arch','arm64','-mmacosx-version-min=14.0','packaging/mac/launcher.c',py/'Python','-o',exe)
    def fix(binary):
        output=sp.check_output(['otool','-arch','arm64','-L',binary],text=True)
        args=[]
        for line in output.splitlines()[1:]:
            dep=line.strip().split(' (compatibility')[0]
            if dep.startswith(str(py)+'/'):
                rel=os.path.relpath(lib/Path(dep).name,binary.parent)
                if Path(dep).name == binary.name:
                    args.extend(['-id','@rpath/'+binary.name])
                else:
                    args.extend(['-change',dep,'@loader_path/'+rel])
        if args:
            run('install_name_tool',*args,binary)
            run('codesign','--force','--sign','-',binary)
    with ThreadPoolExecutor(6) as pool:
        list(pool.map(fix,[exe,lib/'Python',*lib.glob('*.dylib'),*stdlib.glob('lib-dynload/*.so')]))
    print('Runtime built')
if __name__ == '__main__':
    build(Path('dist/VibeWand.app/Contents/Resources'))
