import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {randomUUID} from 'node:crypto';

const dir = path.join(os.homedir(), 'Library/Application Support/AEGIS/Schoology');
const limit = 262144;
const labels = ['Missing', 'Overdue only', 'Submitted', 'Completed', 'Excused', 'Late', 'Unconfirmed'];

function filename(filter) {
  if (!['Recent', 'Missing'].includes(filter)) throw Error('Invalid filter');
  return path.join(dir, 'status-' + filter + '.json');
}

function checkDirectory() {
  const info = fs.lstatSync(dir);
  if (!info.isDirectory() || info.uid !== process.getuid() || (info.mode & 0o077))
    throw Error('Unsafe directory');
}

function validate(scan) {
  filename(scan.filter);
  if (!Array.isArray(scan.items) || !scan.items.length || scan.items.length > 500 ||
      !Number.isSafeInteger(scan.at) || scan.at <= 0 || scan.at > Date.now()+5000 ||
      typeof scan.hasCompletionList !== 'boolean') throw Error('Invalid scan');
  const items = scan.items.map(({title,course,status,recentlyCompleted,grading}) => {
    for (const s of [title,course]) {
      if (typeof s !== 'string' || !s.trim() || s.length > 500 || /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(s))
        throw Error('Invalid label');
    }
    if (!labels.includes(status) || typeof recentlyCompleted !== 'boolean' ||
        (recentlyCompleted && !scan.hasCompletionList) ||
        !['Graded','Not Graded',null].includes(grading)) throw Error('Invalid evidence');
    return {title,course,status,recentlyCompleted,grading};
  });
  return {filter:scan.filter,at:scan.at,hasCompletionList:scan.hasCompletionList,items};
}

export function saveStatuses(input) {
  const scan = validate({...input,at:Date.now()});
  const data = JSON.stringify(scan);
  if (Buffer.byteLength(data)>limit) throw Error('Oversized scan');
  fs.mkdirSync(dir,{recursive:true,mode:0o700});
  checkDirectory();
  const temp = path.join(dir,randomUUID());
  try {
    fs.writeFileSync(temp,data,{flag:'wx',mode:0o600});
    fs.renameSync(temp,filename(scan.filter));
  } finally { fs.rmSync(temp,{force:true}); }
  return scan.items.length;
}

function read(filter) {
  checkDirectory();
  const fd = fs.openSync(filename(filter),fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK);
  try {
    const s = fs.fstatSync(fd);
    if (!s.isFile() || s.nlink !== 1 || s.size > limit || s.uid !== process.getuid() || (s.mode & 0o077))
      throw Error('Unsafe file');
    const scan = validate(JSON.parse(fs.readFileSync(fd,'utf8')));
    if (scan.filter !== filter) throw Error('Wrong filter');
    return scan;
  } finally { fs.closeSync(fd); }
}

export function statusQuery(query, filterCourse) {
  const intent = query.match(/\b(missing|recent|completed|submitted|ungraded|graded)\b/i)?.[1]?.toLowerCase();
  if (!intent) return false;
  const filter = intent === 'missing' ? 'Missing' : 'Recent';
  let scan;
  try { scan = read(filter); }
  catch {
    console.log('No readable ' + filter + ' scan. Open that tab and scan it in AEGIS.');
    return true;
  }
  console.log(filter + ' tab · visible rows scanned ' + new Date(scan.at).toLocaleString());
  if (Date.now()-scan.at > 1200000) console.log('Older than 20 minutes. Rescan to check for changes.');
  if (/\b(today|tomorrow|yesterday)\b/i.test(query)) {
    console.log('These status scans do not include full dates. Try a query without a date.');
    return true;
  }
  if (!scan.hasCompletionList && (intent === 'completed' || intent === 'recent')) {
    console.log('Completion status incomplete. Load Recently Completed in Schoology and rescan Recent.');
  }
  const matches = filterCourse(scan.items,query).filter(item => {
    switch (intent) {
      case 'missing': return item.status === 'Missing';
      case 'submitted': return item.status === 'Submitted';
      case 'completed': return item.recentlyCompleted || item.status === 'Completed';
      case 'ungraded': return item.grading === 'Not Graded';
      case 'graded': return item.grading === 'Graded';
      default: return true;
    }
  });
  if (!scan.hasCompletionList && intent === 'completed' && matches.length === 0) return true;
  for (const item of matches) {
    const facts = [item.status === 'Unconfirmed' ? null : item.status,
      item.recentlyCompleted ? 'Recently Completed' : null, item.grading].filter(Boolean);
    console.log(item.title + ' — ' + item.course + ' · ' + (facts.join(' · ') || 'Unconfirmed'));
  }
  console.log(matches.length + ' matching rows in this scan.');
  return true;
}
