const fs = require("node:fs")
const vm = require("node:vm")
const assert = require("node:assert/strict")
const code = fs.readFileSync("Sources/Features/Terminal/Application/LocalDaemonService.swift","utf8")
const start = code.indexOf("class TelegramBot {")
const end = code.indexOf("globalThis.TelegramBot = TelegramBot;",start)
const timers = []
const context = {__activeBots:[],setTimeout:(run,delay)=>timers.push({run,delay})}
vm.runInNewContext(code.slice(start,end).replaceAll("\\\\","\\") + "\nglobalThis.Bot=TelegramBot",context)
async function check() {
    const bot = new context.Bot("test:fixture")
    let calls=0
    bot.api = async method => {
        if (method === "getMe") return {username:"fixture",id:1}
        if (++calls <= 6) throw Error("offline")
        return []
    }
    await bot.startPolling(500)
    await new Promise(resolve=>setImmediate(resolve))
    for(const expected of [1000,2000,4000,8000,16000,30000,500]) {
        assert.equal(timers.length,1)
        const {run,delay} = timers.shift()
        assert.equal(delay,expected)
        await run()
    }
    bot.stop()
    await timers.shift().run()
    assert.equal(timers.length,0)
    let delivered = 0
    bot.onMessage(()=>delivered++)
    bot.api = async method => {
        if (method === "getMe") return {}
        bot.stop()
        return [{update_id:99,message:{text:"test"}}]
    }
    await bot.startPolling()
    await new Promise(resolve=>setImmediate(resolve))
    assert.equal(delivered,0)
    assert.equal(timers.length,0)
    console.log("PASS: retry backoff, recovery, stopped and in-flight polling")
}
check().catch(e=>{console.error(e); process.exitCode=1})
