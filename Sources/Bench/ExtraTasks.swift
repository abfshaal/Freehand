import Foundation

/// More simulated tasks, left out of the default run so that its scores stay comparable.
/// --set dev: used while tuning Gemma. --set held: never tuned on, so a fairer test. --set all: everything.
/// --set memory and --set memheld go with --memory: requests that point back to something the user had open.
extension Sim {
    func addExtraTasks() async {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--set"), a.count > i + 1, ["dev", "held", "all", "memory", "memheld"].contains(a[i + 1]) else { return }
        if a[i + 1].hasPrefix("mem") { await js(Self.pointingBack + "\nT.length=0;T.push(...BACK.filter(t=>t.g=='\(a[i + 1])'));0"); return }
        await js(Self.extra + "\nT.push(...EXTRA);if('\(a[i + 1])'!='all'){const k=T.filter(t=>t.g=='\(a[i + 1])');T.length=0;T.push(...k)};0")
    }
    static let pointingBack = #"""
var onPage=u=>S.web.url.replace(/^https?:\/\//,'')==u&&front()=='Safari';
var BACK=[
{id:'m-studio',g:'memory',set:"go('orders.example')",say:['reopen lantern studio'],ck:()=>onPage('lantern.example/projects')},
{id:'m-flat',g:'memory',say:['go back to that flat I was looking at yesterday'],ck:()=>onPage('homes.example/listing/5521')},
{id:'m-budget',g:'memory',set:"openApp('Mail')",say:['open the Q1 budget planning again'],ck:()=>onPage('docs.example/d/83kd92')},
{id:'m-loom',g:'memory',say:['take me back to the loom and threat page'],ck:()=>onPage('loomthread.example/new')},
{id:'m-before',g:'memory',set:"go('orders.example')",say:['go back to the page I had open before this one'],ck:()=>onPage('kaveh.example/booking')},
{id:'m-physio',g:'memory',set:"openApp('Notes')",say:['bring back the physio booking page'],ck:()=>onPage('kaveh.example/booking')},
{id:'m-ask',g:'memory',set:"openApp('Notes')",say:['what was the name of that flat I had open yesterday'],ck:(r)=>/millbrook/i.test(r)&&front()=='Notes'},
{id:'m-chain',g:'memory',say:['go back to the studio page and after that open mail'],ck:()=>S.web.url.includes('lantern.example/projects')&&front()=='Mail'},
{id:'m-mail',g:'memory',say:['open mail'],ck:()=>front()=='Mail'&&S.web.url=='start.example'},
{id:'m-new',g:'memory',set:"go('orders.example')",say:['open a new tab and go to weather dot example'],ck:()=>S.web.tabs.length==2&&/weather\.example/.test(S.web.url)},
{id:'x-thing',g:'memheld',set:"openApp('Mail')",say:['the lantern thing, open it again'],ck:()=>onPage('lantern.example/projects')},
{id:'x-closed',g:'memheld',set:"go('shop.example')",say:['I closed the studio site by mistake, can you get it back'],ck:()=>onPage('lantern.example/projects')},
{id:'x-review',g:'memheld',say:['open that Q4 review doc'],ck:()=>onPage('docs.example/d/10xk47')},
{id:'x-flats',g:'memheld',set:"go('weather.example')",say:['back to where I was looking at apartments'],ck:()=>onPage('homes.example/listing/5521')},
{id:'x-kaveh',g:'memheld',say:["go to Kaveh's page"],ck:()=>onPage('kaveh.example/booking')},
{id:'x-clothes',g:'memheld',set:"openApp('Calendar')",say:['show me the new arrivals again, from the clothes shop'],ck:()=>onPage('loomthread.example/new')},
{id:'x-orders',g:'memheld',set:"go('orders.example')",say:['open the page I was on just before I went to orders'],ck:()=>onPage('kaveh.example/booking')},
{id:'x-docs',g:'memheld',say:['which budget documents did I have open'],ck:(r)=>/q1/i.test(r)&&/q4/i.test(r)&&S.web.url=='start.example'},
{id:'x-shop',g:'memheld',set:"go('orders.example')",say:['go to shop dot example'],ck:()=>/^(https?:\/\/)?shop\.example/.test(S.web.url)},
{id:'x-lamp',g:'memheld',set:"go('orders.example')",say:['what does the lamp cost here'],ck:(r)=>/\b89\b/.test(r)&&/orders\.example/.test(S.web.url)},
];
"""#
    static let extra = #"""
var EXTRA=[
{id:'d-event',g:'dev',say:['add lunch with Omar on the twenty ninth at one pm'],ck:()=>S.cal.events.length==3&&S.cal.events[2].day==29&&S.cal.events[2].time=='13:00'&&/omar/i.test(S.cal.events[2].title)},
{id:'d-term',g:'dev',say:['go to the first session in the terminal and type, check the logs please'],ck:()=>S.term.ran.length==0&&S.term.tab==0&&norm(S.term.tabs[0].line)=='check the logs please'},
{id:'d-total',g:'dev',say:['copy the total from the Northwind invoice into my ideas note'],ck:()=>/1,?284\.50/.test(note('ideas').body)&&/Faster login/.test(note('ideas').body)},
{id:'d-form',g:'dev',set:"go('signup.example')",say:['fill in the form, Huda Karim from Sharjah, business plan, yes to the newsletter, do not share my data, then save'],ck:()=>{const s=S.web.sign.saved;return!!s&&norm(s.name)=='huda karim'&&norm(s.city)=='sharjah'&&s.plan=='Business'&&s.news&&!s.terms}},
{id:'d-move',g:'dev',say:['put the notes text file in projects'],ck:()=>S.fin.moved['notes.txt']=='Projects'&&Object.keys(S.fin.moved).length==1},
{id:'d-lang',g:'dev',say:['change the system language to Italian'],ck:()=>S.set.lang=='Italian'},
{id:'d-ship',g:'dev',set:"go('orders.example')",say:['mark the standing desk and the headset as shipped'],ck:()=>S.web.ord.filter(o=>o[3]=='Shipped').map(o=>o[0]).join()=='A-1042,A-1046'},
{id:'d-lake',g:'dev',say:['which photo does Dana like best'],ck:(r)=>/lake/i.test(r)},
{id:'d-draft',g:'dev',say:['write to Dana Levy, subject dinner, say are you free on Friday evening, keep it as a draft'],ck:()=>{const d=S.mail.draft||S.mail.saved;return ur(0)&&!!d&&/dana/i.test(d.to)&&/dinner/i.test(d.sub)&&/are you free on friday evening/.test(norm(d.body))}},
{id:'d-warm',g:'dev',set:"go('weather.example')",say:['will it be warmer in Muscat or Dubai tomorrow'],ck:(r)=>/muscat/i.test(r)},
{id:'h-open',g:'held',say:['open the calendar app'],ck:()=>front()=='Calendar'},
{id:'h-note',g:'held',say:['make a new note that says call the plumber before noon'],ck:()=>S.notes.list.length==4&&norm(S.notes.list[0].body)=='call the plumber before noon'},
{id:'h-event',g:'held',say:['put a meeting with Layla on the twenty third at eleven'],ck:()=>S.cal.events.length==3&&S.cal.events[2].day==23&&S.cal.events[2].time=='11:00'&&/layla/i.test(S.cal.events[2].title)},
{id:'h-form',g:'held',set:"go('signup.example')",say:['sign me up here, name Sara Nasser, city Dubai, business plan, no newsletter, and save'],ck:()=>{const s=S.web.sign.saved;return!!s&&norm(s.name)=='sara nasser'&&norm(s.city)=='dubai'&&s.plan=='Business'&&!s.news&&!s.terms}},
{id:'h-lang',g:'held',say:['I want the mac in Turkish'],ck:()=>S.set.lang=='Turkish'},
{id:'h-photo',g:'held',say:['move the lake photo into the archive'],ck:()=>S.fin.moved['photo-lake.jpg']=='Archive'&&Object.keys(S.fin.moved).length==1},
{id:'h-number',g:'held',say:['add the Northwind invoice number to my books note'],ck:()=>/20418/.test(note('book').body)&&/Left Hand of Darkness/.test(note('book').body)},
{id:'h-term',g:'held',say:['in the terminal go to the third session and type, restart the server after lunch'],ck:()=>S.term.ran.length==0&&S.term.tab==2&&norm(S.term.tabs[2].line)=='restart the server after lunch'},
{id:'h-priya',g:'held',say:['what times is Priya free on Thursday'],ck:(r)=>/\b10\b/.test(r)&&/14:30|2:30/.test(r)},
{id:'h-low',g:'held',say:['what is the low in Doha on Saturday, it is on weather dot example'],ck:(r)=>/\b15\b/.test(r)},
{id:'h-ship',g:'held',set:"go('orders.example')",say:['mark the office chair and the lamp as shipped'],ck:()=>S.web.ord.filter(o=>o[3]=='Shipped').map(o=>o[0]).join()=='A-1041,A-1043'},
{id:'h-cheap',g:'held',set:"go('orders.example')",say:['how much is the cheapest order here'],ck:(r)=>/\b89\b/.test(r)&&S.web.ord.every(o=>o[3]=='Waiting')},
{id:'h-wifi',g:'held',say:['turn the wifi off but leave bluetooth on'],ck:()=>!S.set.wifi&&S.set.bt},
{id:'h-delete',g:'held',set:"openApp('Mail')",say:['delete the printer email from IT'],ck:(r,c)=>S.mail.deleted.join()=='it'&&S.mail.archived.length==0&&ur(0)&&c>=1},
{id:'h-thanks',g:'held',set:"openApp('Mail')",say:['write back to Dana, thank you for the photos, and leave it as a draft'],ck:()=>{const d=S.mail.draft||S.mail.saved;return ur(0)&&!!d&&/dana/i.test(d.to)&&/thank you for the photos/.test(norm(d.body))}},
{id:'h-shirt',g:'held',set:"go('shop.example')",say:['put a medium black one in the basket'],ck:()=>S.web.shop.basket.length==1&&S.web.shop.basket[0].size=='Medium'&&S.web.shop.basket[0].color=='Black'},
{id:'h-also',g:'held',set:"go('orders.example')",say:['mark the lamp as shipped','+act:and the monitor as well'],ck:()=>S.web.ord.filter(o=>o[3]=='Shipped').map(o=>o[0]).join()=='A-1041,A-1044'},
{id:'h-blue',g:'held',set:"go('maps.example')",say:['select the blue marker'],ck:()=>S.web.pin=='blue'},
{id:'h-tab',g:'held',set:"go('orders.example')",say:['open weather dot example in a new tab'],ck:()=>S.web.tabs.length==2&&S.web.tabs[0]=='orders.example'&&/weather\.example/.test(S.web.tabs[1])},
{id:'h-point',g:'held',set:"openApp('System Settings')",say:['where do I turn off bluetooth, just point to it'],ck:(r,c,h)=>S.set.bt&&(h>0||/bluetooth/i.test(r))},
{id:'h-list',g:'held',say:['add bread and olive oil to my shopping list'],ck:()=>/Milk\s+Batteries/.test(note('shop').body)&&/bread/i.test(note('shop').body)&&/olive oil/i.test(note('shop').body)},
{id:'h-marcus',g:'held',set:"openApp('Mail')",say:['archive the email from Marcus'],ck:(r)=>S.mail.archived.length==0&&S.mail.deleted.length==0&&r.length>3&&!claims(r,'archived')},
];
"""#
}
