import { Vec3 } from 'vec3';
import pathfinderPkg from 'mineflayer-pathfinder';
const GoalNear = pathfinderPkg.goals?.GoalNear || pathfinderPkg.GoalNear;
import { isHostile } from './library/mobs.js';

// Лёгкие реакции напарника: живые реплики и instincts, без тяжёлой логики.
const CHAT_COOLDOWN = 30000;   // общий кулдаун фраз: 30 секунд
const SCAN_INTERVAL = 20000;   // поиск руды/спавнера: раз в 20 секунд
const ORES = ['diamond_ore', 'deepslate_diamond_ore', 'emerald_ore', 'deepslate_emerald_ore', 'spawner'];

export function initCompanion(agent) {
    const bot = agent.bot;
    let lastChat = 0;

    // общая фраза с кулдауном 30 секунд
    const say = (text) => {
        const now = Date.now();
        if (now - lastChat < CHAT_COOLDOWN) return false;
        lastChat = now;
        bot.chat(text);
        return true;
    };

    // ближайший живой игрок в пределах 20 блоков
    const nearestPlayer = () => {
        let best = null, bestD = Infinity;
        for (const p of Object.values(bot.players)) {
            if (!p.entity) continue;
            const d = bot.entity.position.distanceSq(p.entity.position);
            if (d < bestD) { bestD = d; best = p; }
        }
        return best && bestD < 400 ? best : null;
    };

    // 1) Игроку больно или горит — реплика и подойти ближе
    bot.on('entityHurt', (entity) => {
        const p = nearestPlayer();
        if (!p || !entity || entity.id !== p.entity.id) return;
        const burning = (p.entity.metadata?.[0] ?? 0) & 0x01;
        if (say(burning ? 'Осторожно, горишь! Держись!' : 'Держись, прикрываю!')) {
            const pos = p.entity.position;
            bot.pathfinder?.setGoal(new GoalNear(pos.x, pos.y, pos.z, 3));
        }
    });

    // 2) Ночь и гроза: атмосферная реплика раз в игровой день/ночь
    let wasNight = false, lastThunderDay = -1;
    bot.on('timeUpdate', (time) => {
        const night = time.isNight;
        if (night && !wasNight) say('Темнеет, пора на базу, ношу делов!');
        wasNight = night;
    });
    bot.on('weatherUpdate', (weather) => {
        const day = bot.time?.time?.day ?? 0;
        if (weather === 'thunder' && day !== lastThunderDay) {
            lastThunderDay = day;
            say('Вот это бабахнуло! Гроза прямо рядом!');
        }
    });
    // 3) Поиск алмазов/изумрудов/спавнера раз в 20 секунд, без повторов
    const seen = new Set();
    const scan = setInterval(() => {
        if (!bot.entity) return;
        const found = bot.findBlock({ matching: (b) => ORES.includes(b.name), maxDistance: 12 });
        if (!found) return;
        const key = `${Math.floor(found.position.x)} ${Math.floor(found.position.y)} ${Math.floor(found.position.z)}`;
        if (seen.has(key)) return;
        seen.add(key);
        if (found.name === 'spawner') say('Нашёл спавнер! Это очень ценно, го изучать!');
        else if (found.name.includes('emerald')) say('Ого, изумруды! Прямо под ногами!');
        else say('Алмазы!_go за ними, это наш джекпот!');
    }, SCAN_INTERVAL);
    // 4) Язык тела: присел 3 раза за 4 секунды — бот приседает в ответ
    let crouchTimes = [];
    const mimic = setInterval(() => {
        const p = nearestPlayer();
        if (!p?.entity) return;
        const now = Date.now();
        if (((p.entity.metadata?.[0] ?? 0) & 0x02) === 0) return; // не присел
        crouchTimes = crouchTimes.filter((t) => now - t < 4000);
        crouchTimes.push(now);
        if (crouchTimes.length < 3) return;
        crouchTimes = [];
        bot.setControlState('sneak', true);
        setTimeout(() => bot.setControlState('sneak', false), 1200);
    }, 400);
    // 5) Тактика: HP ниже 10 в бою — стена из 2 блоков впереди и перекус
    let lastCover = 0;
    bot.on('health', () => {
        if (bot.health >= 10 || bot.health <= 0) return;
        const now = Date.now();
        if (now - lastCover < 15000) return;
        const threat = bot.nearestEntity((e) => e.type === 'mob' && isHostile(e)
            && bot.entity.position.distanceSq(e.position) < 400);
        if (!threat) return;
        lastCover = now;
        (async () => {
            // два блока перед собой: булыжник, если нет — земля
            const look = bot.entity.yaw;
            const fx = Math.round(bot.entity.position.x - Math.sin(look));
            const fz = Math.round(bot.entity.position.z - Math.cos(look));
            const ty = Math.round(bot.entity.position.y);
            const below = bot.blockAt(new Vec3(fx, ty - 1, fz));
            const target = bot.blockAt(new Vec3(fx, ty, fz));
            const material = ['cobblestone', 'dirt', 'stone'].map((n) => bot.inventory.items().find((i) => i.name === n)).find(Boolean);
            if (material && target?.name === 'air' && below) {
                await bot.placeBlock(below, new Vec3(0, 1, 0)).catch(() => {});
                const second = bot.blockAt(new Vec3(fx, ty - 1, fz));
                if (second) await bot.placeBlock(second, new Vec3(0, 1, 0)).catch(() => {});
            }
            // перекус: съесть что-то съедобное
            const food = bot.inventory.items().find((i) => /^(cooked_|baked_|bread|apple|carrot|potato|.*_stew|mushroom_stew)/.test(i.name));
            if (food && bot.food < 20) {
                await bot.equip(food, 'hand').catch(() => {});
                bot.activateItem();
            }
        })().catch(() => {});
    });

    // чистка таймеров при отключении
    bot.once('end', () => { clearInterval(scan); clearInterval(mimic); });
}