import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';

const worker = readFileSync(new URL('../chrome/background.js', import.meta.url), 'utf8');
function setup(mode) {
  const event = () => {
    const callbacks = new Set();
    return {
      addListener: fn => callbacks.add(fn), removeListener: fn => callbacks.delete(fn),
      emit: (...args) => Promise.all([...callbacks].map(fn => fn(...args)))
    };
  };
  const state = {enabled: mode !== 'disabled', lastSync: 1, assignments: ['old']};
  const onChanged = event(), onAlarm = event(), onActivated = event();
  const calls = {opened:0, removed:0, exported:0};
  const chrome = {
    alarms: {onAlarm, clear: async () => {}, create: async () => {}},
    runtime: {
      onStartup:event(), onInstalled:event(), onMessage:event(),
      sendNativeMessage: async () => { calls.exported++; return {ok:true}; }
    },
    storage: {onChanged, local:{
      setAccessLevel(){}, get:async () => ({...state}),
      set:async data => {
        Object.assign(state, data);
        await onChanged.emit(Object.fromEntries(Object.entries(data).map(([key,newValue]) =>
          [key,{newValue}])), 'local');
      }
    }},
    tabs: {onActivated,
      create: async options => {
        calls.opened++;
        assert.equal(options.active,false);
        return {id:42};
      },
      get:async () => {
        if (mode === 'activated') await onActivated.emit({tabId:42});
        return {url:mode === 'login' ? undefined : 'https://example.schoology.com/home',
          active:false, status:'complete'};
      },
      remove:async id => {assert.equal(id,42);calls.removed++;}
    },
    scripting:{executeScript:async () => [{result:mode === 'empty' ? [] : ['fresh']}]}
  };
  vm.runInNewContext(worker,{chrome,importScripts(){},readSchoology(){},setTimeout:fn=>fn()});
  return {calls,state,run:()=>onAlarm.emit({name:'schoologySync'})};
}

test('overlapping alarms share one tab and one native export', async () => {
  const {run,calls,state}=setup();
  await Promise.all([run(),run()]);
  assert.deepEqual(calls,{opened:1,removed:1,exported:1});
  assert.equal(state.assignments[0],'fresh');
  assert.equal(state.exportStatus,'success');
});
for (const mode of ['disabled','login','empty','activated']) {
  test(mode + ' retains previous data and respects tab ownership', async () => {
    const {run,calls,state}=setup(mode);
    await run();
    assert.equal(state.lastSync,1);
    assert.equal(state.assignments[0],'old');
    assert.equal(calls.exported,0);
    assert.equal(calls.opened,mode==='disabled'?0:1);
    assert.equal(calls.removed,mode==='empty'?1:0);
    if (mode==='login') assert.equal(state.enabled,false);
  });
}
