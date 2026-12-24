import { Vec3 } from 'vec3';
import pathfinderPkg from 'mineflayer-pathfinder';
const GoalNear = pathfinderPkg.goals?.GoalNear || pathfinderPkg.GoalNear;
import { isHostile } from './library/mobs.js';

// Тихие реакции напарника (режим максимальной производительности):
// только полезные физические действия, без болтовни в чат.
// Реплики про гром, ночь и находки убраны; на урон — тихо подбежать и прикрыть.

export function initCompanion(agent) {
    const bot = agent.bot;

    // ближайший живой игрок в пределах 20 блоков
    const nearestPlayer = () => {
        let best = null, bestD = Infinity;
        for (const p of Object.values(bot.players)) {
            if (!p.entity) continue;
            const d = bot.entity.position.distanceTo(p.entity.position);
            if (d < bestD) { bestD = d; best = p; }
        }
        return best && bestD < 20 ? best : null;
    };

    // 1) Игроку больно или горит — тихо подбежать и прикрыть (без реплик, с кулдауном)
    let lastHelp = 0;
    bot.on('entityHurt', (entity) => {
        const p = nearestPlayer();
        if (!p || !entity || entity.id !== p.entity.id) return;
        const now = Date.now();
        if (now - lastHelp < 10000) return; // не спамить сменой цели pathfinder
        lastHelp = now;
        const pos = p.entity.position;
        bot.pathfinder?.setGoal(new GoalNear(pos.x, pos.y, pos.z, 3));
    });

    // 2) Язык тела: присел 3 раза за 4 секунды — бот приседает в ответ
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

    // 3) Тактика: HP ниже 10 в бою — стена из 2 блоков впереди и перекус
    let lastCover = 0;
    bot.on('health', () => {
        if (bot.health >= 10 || bot.health <= 0) return;
        const now = Date.now();
        if (now - lastCover < 15000) return;
        const threat = bot.nearestEntity((e) => e.type === 'mob' && isHostile(e)
            && bot.entity.position.distanceTo(e.position) < 20);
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

    // 4) Сплочённость отряда: раз в 15 секунд проверяем дистанцию до ближайшего товарища
    // (союзный бот отряда или игрок). Если бот отбился от группы дальше 40 блоков и не занят
    // срочным боем (рядом нет враждебных мобов) — тихо подтягиваемся к товарищу ближе
    // блоков 12, чтобы отряд путешествовал вместе и не разбредался по всей карте.
    // Никакого чат-спама: только смена цели pathfinder.
    let lastCohesion = 0;
    const cohesion = setInterval(() => {
        if (bot.health <= 0) return;
        // срочный бой: враждебный моб рядом — не мешаемся
        const threat = bot.nearestEntity((e) => e.type === 'mob' && isHostile(e)
            && bot.entity.position.distanceTo(e.position) < 16);
        if (threat) return;
        // ближайший товарищ: любой союзный бот отряда или игрок (кроме себя)
        let mate = null, mateD = Infinity;
        for (const p of Object.values(bot.players)) {
            if (!p.entity || p.username === bot.username) continue;
            const d = bot.entity.position.distanceTo(p.entity.position);
            if (d < mateD) { mateD = d; mate = p; }
        }
        if (!mate || mateD <= 40) return; // в пределах группы — не мешаем
        const now = Date.now();
        if (now - lastCohesion < 20000) return; // не пересчитываем путь каждый тик
        lastCohesion = now;
        const pos = mate.entity.position;
        bot.pathfinder?.setGoal(new GoalNear(pos.x, pos.y, pos.z, 12));
    }, 15000);

    // чистка таймеров при отключении
    bot.once('end', () => { clearInterval(mimic); clearInterval(cohesion); });
}