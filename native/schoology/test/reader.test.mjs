import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {readFileSync} from 'node:fs';
import {validateAssignments} from '../validate.mjs';
const code = readFileSync(new URL('../chrome/reader.js',import.meta.url),'utf8');
function run(pathname, document, fn) {
  return vm.runInNewContext(code+'\n'+fn+'()', {
    location:{origin:'https://example.schoology.com',pathname},document
  });
}
test('Missing filter keeps badge and overdue-only rows distinct',()=>{
  const items=['Quiz\nMissing\nScience','Essay\nEnglish','Missing\nWriting'];
  const data=run('/home/assignments',{
    querySelector:()=>({getAttribute:()=> 'Missing'}),
    querySelectorAll:s=>s.includes('recently-completed')?[]:items.map(prefix=>({querySelector:()=>null,innerText:prefix+'\n|\nFormative\nOverdue  \nMon, Dec 21',getClientRects:()=>[1]}))
  },'readAssignmentStatuses');
  assert.deepEqual(Array.from(data.items,x=>x.status),['Missing','Overdue only','Overdue only']);
});
test('read-only dashboard title survives validation without inventing a link',()=>{
  const row={getClientRects:()=>[1],querySelector:s=>s.includes('readonly')?{innerText:'Practice'}:null,
    querySelectorAll:()=>[{innerText:'Due tomorrow'},{innerText:'Math'}]};
  const items=run('/home',{querySelector:s=>s.includes('overdue')?null:{querySelectorAll:()=>[row]}},'readSchoology');
  assert.equal(validateAssignments(items)[0].url,null);
  assert.equal(items[0].title,'Practice');
  assert.throws(()=>validateAssignments([{...items[0],url:undefined}]));
});

function scanRecent(grades, courses, picker='All Courses', filter='Recent') {
  const rows=grades.map(grade=>({
    innerText:'Quiz\nMath\n|\nFormative\n'+grade,
    querySelector:()=>({getAttribute:()=> 'Grade is '+grade}),
    getClientRects:()=>[1]
  }));
  const sidebar=courses.map(course=>({
    getClientRects:()=>[1],
    querySelector:s=>s==='.infotip'?{getAttribute:()=>course+' : Section'}:s.endsWith('grade')?{innerText:'4'}:{innerText:'assignment.\nQuiz'}
  }));
  return run('/home/assignments',{
    querySelector:s=>s.startsWith('#')?{value:picker}:{getAttribute:()=>filter},
    querySelectorAll:s=>s.includes('recently-completed')?sidebar:rows
  },'readAssignmentStatuses').items;
}
test('decimal and zero grades never imply submission',()=>{
  for (const score of ['0','3.6','3']) {
    const [item]=scanRecent([score],[]);
    assert.equal(item.grade,score);
    assert.equal(item.status,'Unconfirmed');
    assert.equal(item.recentlyCompleted,false);
  }
});
test('a completed assignment can still be ungraded',()=>{
  const [item]=scanRecent(['Not Graded'],['Math  ']);
  assert.equal(item.grade,'Not Graded');
  assert.equal(item.recentlyCompleted,true);
});
test('ambiguous titles and other courses cannot establish completion',()=>{
  for(const courses of [['English'],['Math','Math']])
    assert.equal(scanRecent(['3'],courses)[0].recentlyCompleted,false);
  assert.ok(scanRecent(['3','0'],['Math']).every(item=>!item.recentlyCompleted));
});
test('Recent includes unique sidebar-only rows once and keeps main grades',()=>{
  const items=scanRecent(['3'],['Math','Science','History']);
  assert.equal(items.length,3);
  assert.deepEqual(Array.from(items,i=>i.grade),['3','4','4']);
  assert.ok(items.every(i=>i.recentlyCompleted));
  assert.equal(scanRecent(['3'],['History','History']).length,1);
});
test('sidebar extras never enter a course-filtered or Missing scan',()=>{
  assert.equal(scanRecent(['3'],['Science'],'Math').length,1);
  assert.equal(scanRecent(['3'],['Science'],'All Courses','Missing').length,1);
});
