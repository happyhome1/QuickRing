import AppKit
import QuickRingCore
import WebKit

/// A non-interactive, offline smoke test for the signed app bundle. No menu item, real
/// clipboard, personal space, global shortcut or external application is used.
enum NativeCheck {
    static func run(web: WKWebView, completion: @escaping (Result<String, Error>) -> Void) {
        let script = #"""
            const select = s => document.querySelector(s)
            const check = (condition, msg) => { if (!condition) throw new Error(msg) }
            check(window.quickRingReady && select('#content').dataset.view === 'welcome', 'welcome')
            await chooseSpace('example')
            check(select('#content').dataset.view === 'tasks' && document.querySelectorAll('.task-row').length === 5,'example')
            const input = select('.quick input')
            input.value = '23:30-01:00 本地自检'
            input.dispatchEvent(new Event('input',{bubbles:true}))
            await submitKey()
            check(document.body.textContent.includes('本地自检') && meta.badge.pending === 5,'create')
            let result = await rpc('tasks',{day:meta.today})
            const item = result.items.find(i=>i.title === '本地自检')
            check(item && item.plan.mode === 'timed' && item.plan.day !== item.plan.endDay,'overnight')
            let denied = false
            try { await rpc('save',{kind:'task',action:'create',title:'deny',targets:['apple'],requestId:crypto.randomUUID()}) }
            catch(e) { denied = e.code === 'DENIED' }
            check(denied,'explicit sync only')
            await go({view:'calendars'})
            check(select('#content').textContent.includes('Apple 日历') && select('#content').textContent.includes('稍后配置授权'),'calendar page')
            const info = await rpc('calendar.info')
            check(info.targets.length === 3 && info.targets.every(t=>!t.connected),'no test credentials')
            let blocked=false
            try { await rpc('calendar.info',{id:item.id,version:item.version}) }
            catch(e){blocked=e.code==='EXAMPLE'}
            check(blocked,'examples cannot be sent')
            blocked=false
            try { await rpc('calendar.perform',{id:item.id,version:item.version,service:'feishu',action:'create',key:'fake'}) }
            catch(e){blocked=e.code==='DENIED'}
            check(blocked,'no test transport')
            await go({view:'capture'})
            const body = select('textarea')
            body.value = '隔离记录\n第二行'
            body.dispatchEvent(new Event('input',{bubbles:true}))
            await submitKey()
            result = await rpc('list',{scope:'captures',query:'第二行'})
            check(result.total === 1,'capture')
            await go({view:'skills'})
            result = await rpc('list',{scope:'skills'})
            check(result.total === 12 && !('body' in result.items[0]),'skills')
            await go({view:'favorites'})
            check((await rpc('list',{scope:'favorites',query:'达芬奇 #剪辑 #视频创作'})).total===1,'search')
            await go({view:'tasks'})
            motion.foldState(true)
            check(select('.stage').classList.contains('collapsed'),'fold')
            motion.chooseMode("off")
            motion.foldState(false)
            select('#notice').hidden = true
            const bounds = select('.dial').getBoundingClientRect()
            check(Math.round(bounds.width) === 438 && Math.round(bounds.left) === 567,'layout '+JSON.stringify(bounds))
            return 'Native WebKit passed: isolated start, 6 task rows, cross-day save, local save, calendar controls, demo protection, capture, 12 skills, multi-tag search, fold and layout.'
            """#
        web.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
            switch result {
            case .failure(let error): completion(.failure(error))
            case .success(let value):
                guard let message = value as? String else {
                    completion(.failure(RingError("CHECK", "测试结果异常。")))
                    return
                }
                if ProcessInfo.processInfo.environment["QUICKRING_TEST_CAPTURE"] == "1" {
                    web.takeSnapshot(with: nil) { image, error in
                        if let data = image?.tiffRepresentation,
                            let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
                        {
                            print("PNG=" + png.base64EncodedString())
                        }
                        completion(.success(message))
                    }
                } else {
                    completion(.success(message))
                }
            }
        }
    }
}
