export async function verifySandboxPayment(store,provider,target,includePending=false) {
  const {paid,pending} = await provider.transactions(target,includePending);
  if (paid.length) await store("record",target.order,target.bill,JSON.stringify(paid));
  return {verified:paid.length>0,pending};
}

export async function runSandboxReconciliation(store,provider) {
  const jobs = await store("claimReconciliation");
  const outcomes = await Promise.allSettled(jobs.map(async target=>{
    let result = "failed";
    try {
      const {pending} = await verifySandboxPayment(store,provider,target,true);
      result = pending ? "pending" : "clear";
    } catch {
      // The lease is still held. Schedule a safe retry without recreating the bill.
    }
    await store("finishReconciliation",target.token,result);
  }));
  if (outcomes.some(outcome=>outcome.status==="rejected")) throw Error("Sandbox reconciliation could not finish a batch.");
}

export function startSandboxReconciliation(store,provider) {
  let stopped = false;
  let timer;
  let running;
  function tick() {
    running = runSandboxReconciliation(store,provider).catch(()=>{
      console.error("Sandbox payment checks could not finish. The worker will retry.");
    }).finally(()=>{
      if (!stopped) timer=setTimeout(tick,15000);
    });
  }
  tick();
  return async ()=>{
    stopped=true;
    clearTimeout(timer);
    await running;
  };
}
