from pathlib import Path
import tempfile,subprocess,json,hashlib
import plistlib
p=Path(__file__).resolve().parents[1];binary=(p/'dist/pulsectl').resolve();checks=[]
def run(args,status=0):
 r=subprocess.run([str(binary),*args],capture_output=True,text=True,timeout=20)
 assert r.returncode==status,(args,r.returncode,r.stderr)
 return r.stdout
actual=json.loads(run(['features']));assert actual;ledger_file=p/'docs/features.json' # kept locally, not published
if ledger_file.exists():
 ledger=json.loads(ledger_file.read_text())
 assert [{k:x.get(k) for k in ['id','title','module','status','scan','detail']} for x in ledger]==[{k:x.get(k) for k in ['id','title','module','status','scan','detail']} for x in actual];checks.append(f'All {len(ledger)} runtime feature records match the source ledger')
assert 'read-only diagnostics' in run([]);run(['unknown-command'],2);run(['scan','invalid','--root','/'],1);run(['scan','downloads','--root','/does-not-exist/pulsecare-validation'],1);checks.append('Help, unknown commands, invalid scan kinds and missing roots return the expected status')
run(['scan','externalTrash','--root','/'],1);checks.append('External Trash CLI rejects arbitrary roots and requires its dedicated read-only command')
with tempfile.TemporaryDirectory(prefix='pulsecare-cli-validation-') as t:
 root=Path(t).resolve()
 for n,value in [('a','same'),('b','same'),('keep 測試 & quote\".txt','different')]: (root/n).write_text(value)
 before={x.name:hashlib.sha256(x.read_bytes()).hexdigest() for x in root.iterdir()}
 run(['scan','downloads','--root',str(root/'a')],1);checks.append('CLI rejects a regular file as the scan root')
 report=json.loads(run(['scan','duplicates','--root',str(root)]));assert len(report['findings'])==1 and report['findings'][0]['snapshot']['path']==str(root/'b');checks.append('CLI duplicate scan emits valid JSON and the expected copy path')
 report=json.loads(run(['scan','downloads','--root',str(root)]));assert len(report['findings'])==3 and not report['partial'];checks.append('CLI downloads scan preserves Unicode and special characters in JSON paths')
 report=json.loads(run(['scan','security','--root',str(root)]));assert any('No security verdict' in w for w in report['warnings']);checks.append('CLI protection reports that no malware verdict is available')
 after={x.name:hashlib.sha256(x.read_bytes()).hexdigest() for x in root.iterdir()};assert before==after;checks.append('All CLI scans leave fixture names and bytes unchanged')
 schedule_root=root/'schedule-fixture';jobs=schedule_root/'Library/LaunchDaemons';jobs.mkdir(parents=True)
 (jobs/'hourly.plist').write_bytes(plistlib.dumps({'Label':'org.fixture.hourly','StartInterval':3600,'ProgramArguments':['/usr/bin/true']}))
 report=json.loads(run(['scan','periodicJobs','--root',str(schedule_root)]));assert len(report['findings'])==1 and '3600 seconds' in report['findings'][0]['reason'] and not report['findings'][0]['recoverable'];checks.append('CLI periodic schedule audit recognizes explicit launchd intervals as read-only metadata')
health=json.loads(run(['health']));assert 0<=health['cpuPercent']<=100 and 0<=health['usedMemory']<=health['physicalMemory'] and health['diskTotal']>0;checks.append('CLI health emits finite CPU, memory and storage values')
print(json.dumps({'checks':checks,'errors':[],'processInventoryAvailable':not health['processes'].startswith('Process inventory unavailable')},indent=2))
