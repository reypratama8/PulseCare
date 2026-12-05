import os
import json
import hashlib
import subprocess
import time
import argparse
from pathlib import Path
parser=argparse.ArgumentParser(description="Verify that PulseCare survives a rebuild without changing its executable inode or bytes.")
parser.add_argument("--work-dir", required=True, type=Path)
args=parser.parse_args()
project=Path(__file__).resolve().parents[1]
root=args.work_dir.resolve()
root.mkdir(parents=True,exist_ok=True)
app=project/'dist/PulseCare.app'
executable=app/'Contents/MacOS/PulseCare'
scratch=root/'build'
old_inode=executable.stat().st_ino
old_hash=hashlib.sha256(executable.read_bytes()).hexdigest()
log=(root/'running-rebuild.log').open('w')
probe=root/'probe.json'
process=subprocess.Popen([str(executable),'--probe-idle',str(probe),'--probe-seconds','20'],stdout=log,stderr=subprocess.STDOUT)
try:
 time.sleep(2)
 assert process.poll() is None,'Probe exited before rebuild'
 environment=os.environ.copy()
 environment['PULSE_BUILD_DIR']=str(scratch)
 result=subprocess.run([str(project/'scripts/build.sh')],env=environment,stdout=log,stderr=subprocess.STDOUT,timeout=90)
 assert result.returncode==0,'Rebuild failed'
 assert process.poll() is None,'Probe terminated during rebuild'
 new_inode=executable.stat().st_ino
 assert new_inode!=old_inode,'Installed executable inode was reused'
 previous=[p for p in scratch.glob('previous-*-PulseCare.app/Contents/MacOS/PulseCare') if p.stat().st_ino==old_inode]
 assert len(previous)==1,'Running executable was not preserved'
 assert hashlib.sha256(previous[0].read_bytes()).hexdigest()==old_hash,'Original executable bytes changed'
 subprocess.run(['/usr/bin/codesign','--verify','--deep','--strict',str(app)],check=True,stdout=log,stderr=subprocess.STDOUT)
 code=process.wait(timeout=45)
 assert code==0 and probe.exists(),'Probe did not finish normally'
 report={'runningAppSurvivedRebuild':True,'previousExecutableInodeAndBytesPreserved':True,'newExecutableUsesDifferentInode':True,'newSignatureVerified':True,'probeExitCode':code}
 (root/'validation.json').write_text(json.dumps(report,indent=2)+'\n')
 print(json.dumps(report,indent=2))
finally:
 if process.poll() is None:process.terminate();process.wait(timeout=5)
 log.close()
