import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawnSync,execFileSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';

test('native status scans stay separate and do not infer submissions from scores', t => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(),'schoology-'));
  t.after(()=>fs.rmSync(home,{recursive:true,force:true}));
  const origin = 'chrome-extension://'+'a'.repeat(32)+'/';
  const options = {cwd:fileURLToPath(new URL('../',import.meta.url)),
    env:{...process.env, HOME:home, AEGIS_SCHOOLOGY_ORIGIN:origin},timeout:3000};
  function send(filter,items,hasCompletionList=true) {
    const data = Buffer.from(JSON.stringify({type:'statuses',scan:{filter,hasCompletionList,items}}));
    const size = Buffer.alloc(4);
    size.writeUInt32LE(data.length);
    const child = spawnSync(process.execPath,['chrome-host.mjs',origin],
      {...options,input:Buffer.concat([size,data])});
    assert.equal(child.status,0,child.stderr.toString());
    assert.equal(child.stdout.readUInt32LE(),child.stdout.length-4);
    return JSON.parse(child.stdout.subarray(4)).ok;
  }
  function ask(query) {
    return execFileSync(process.execPath,['query.mjs',query],options).toString();
  }
  const row={title:'Essay',course:'English',status:'Unconfirmed',grading:'Not Graded',recentlyCompleted:true};
  assert.match(ask('missing'),/No readable/);
  assert.ok(send('Recent',[row,{...row,title:'Discussion',grading:'Graded',recentlyCompleted:false,grade:'private'}]));
  assert.ok(send('Missing',[{...row,status:'Overdue only'},{...row,title:'Quiz',status:'Missing',recentlyCompleted:false}]));
  assert.equal(send('../bad',[row]),false);
  assert.equal(send('Recent',[{...row,status:'made up'}]),false);
  assert.match(ask('completed'),/Essay.*Recently Completed.*Not Graded/);
  assert.match(ask('graded'),/Discussion/);
  assert.match(ask('submitted'),/0 matching/);
  assert.match(ask('missing'),/Quiz/);
  assert.doesNotMatch(ask('missing'),/Essay/);
  assert.ok(send('Recent',[{...row,recentlyCompleted:false,grade:'private'}],false));
  const incomplete=ask('completed');
  assert.match(incomplete,/Completion status incomplete/);
  assert.doesNotMatch(incomplete,/0 matching/);
  assert.match(ask('recent'),/Essay/);
  const file=path.join(home,'Library/Application Support/AEGIS/Schoology/status-Recent.json');
  assert.equal(fs.statSync(file).mode & 0o777,0o600);
  assert.doesNotMatch(fs.readFileSync(file,'utf8'),/private/);
});
