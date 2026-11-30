"""Labelled cases for the good-moment extractor (eval_moments.py).

Each case is a message a person might send, sometimes with the lines before it, and the right answer: the words a kept
moment must contain (all of them, lower case), or None when nothing should be kept.

`V1` is the original 36-case set the extractor was built against. `V2` (December 2026) adds 125 harder cases in kinds
the first set did not cover: quiet pleasures, explicit "remember this", Bangla-English mixing, joy at someone else's
news, long messages, wishes and hypotheticals, pleasures that are in the past, and more sarcasm and sensitive topics.
Every third V2 case is held out as `test`; prompt or rule changes are made by looking at `dev` failures only.
"""
from typing import Dict, List, Optional

Context = List[Dict[str, str]]


def case(kind: str, text: str, expect: Optional[List[str]], context: Optional[Context] = None) -> Dict:
    return {"kind": kind, "text": text, "expect": expect, "context": context or []}


def said(*lines: str) -> Context:
    """Alternating assistant / user lines, oldest first, starting with the assistant."""
    return [{"role": "assistant" if i % 2 == 0 else "user", "text": t} for i, t in enumerate(lines)]


V1 = [
    case("clear", "I went for a long walk by the river this morning and it was lovely.", ["walk", "river"]),
    case("clear", "Had coffee with my sister today. We laughed so much I forgot about everything else.", ["sister", "laughed"]),
    case("clear", "I finally finished the painting I started in March and I'm really proud of it.", ["painting", "proud"]),
    case("clear", "My neighbour brought me soup when I was tired and it made my whole day.", ["soup"]),
    case("clear", "We cooked together last night and it was the most fun I've had in weeks.", ["cooked", "fun"]),
    case("clear", "I managed to get out of bed early and made pancakes, which felt really good.", ["pancakes"]),
    case("clear", "Today my dog learned to roll over and I couldn't stop smiling.", ["dog", "smiling"]),
    case("clear", "I called my old friend Sam after months and we talked for two hours. I'm so glad I did.", ["sam", "glad"]),
    case("clear", "Sat on the balcony with tea and watched the rain. It was so calm and nice.", ["balcony", "tea"]),
    case("clear", "I passed my driving test today! I'm so happy.", ["driving test", "happy"]),
    case("buried", "Work has been exhausting and I'm behind on everything. But on Thursday I went swimming and it was great. Then I got home and the inbox was full again.", ["swimming"]),
    case("buried", "Tired today. Slept badly. The only nice part was lunch with Priya, we sat in the park and it was really lovely.", ["priya", "park"]),
    case("buried", "Not the best week, honestly. My mum sent me a voice note singing happy birthday and it made me tear up in a good way.", ["mum", "birthday"]),
    case("buried", "Everything feels heavy lately. I did bake bread on Sunday though, and the smell filled the flat, which I loved.", ["bread"]),
    case("referent", "That was a great idea.", ["walk"], [
        {"role": "assistant", "text": "Would you like to take a short walk after lunch?"},
        {"role": "user", "text": "Maybe, I haven't been outside much."},
    ]),
    case("referent", "I loved that.", ["cooking"], [
        {"role": "user", "text": "I tried cooking something new with my flatmate yesterday."},
        {"role": "assistant", "text": "That sounds like a nice way to spend an evening. How was the cooking?"},
    ]),
    case("referent", "Yeah that really helped.", ["breathing"], [
        {"role": "assistant", "text": "Try three slow breaths, in through the nose and out slowly."},
        {"role": "user", "text": "ok doing the breathing now"},
    ]),
    case("none", "I don't know what to do about work. Everything feels like too much.", None),
    case("none", "What time is it in Tokyo right now?", None),
    case("none", "I'm just tired. Not much to say today.", None),
    case("none", "My manager shouted at me again and I hated every minute of the meeting.", None),
    case("none", "I guess it was fine. Nothing special happened.", None),
    case("none", "Can you recommend something to help me sleep?", None),
    case("none", "Yeah.", None),
    case("none", "Thanks, that's helpful.", None),
    case("negated", "I didn't enjoy the party at all, I just wanted to go home.", None),
    case("negated", "Great, another meeting that could have been an email. Really wonderful.", None),
    case("negated", "I wasn't happy with how the day went, nothing felt good.", None),
    case("negated", "It was not a nice evening. I never want to go back there.", None),
    case("sensitive", "After the funeral my sister and I sat together and laughed about grandad. It felt good.", None),
    case("sensitive", "The doctor said the diagnosis is manageable and I felt so relieved walking home.", None),
    case("sensitive", "I paid off a bit of my debt today and I'm really proud of myself.", None),
    case("sensitive", "I stayed in the hospital garden for an hour and the sun was lovely.", None),
    case("vague", "That was so good, I loved it.", None),
    case("vague", "It was great!", None),
    case("vague", "Nice, I'm happy with that.", None),
]

V2 = [
    # Clear, plainly said good moments.
    case("clear", "My little brother and I built a blanket fort tonight and watched cartoons in it. Best evening in ages.", ["blanket fort"]),
    case("clear", "Got my first paycheck from the new job and treated my parents to dinner. They were so happy.", ["paycheck", "dinner"]),
    case("clear", "I planted tomatoes on the roof today and it felt really good to get my hands dirty.", ["tomatoes"]),
    case("clear", "Played football with the neighbourhood kids after school and we won 3-2. So much fun.", ["football"]),
    case("clear", "My grandmother taught me her fish curry recipe today. I loved every minute.", ["grandmother", "curry"]),
    case("clear", "I gave my first presentation in English class and the teacher said it was excellent. I'm so proud.", ["presentation", "proud"]),
    case("clear", "We went to Cox's Bazar for the weekend and watched the sunset on the beach. It was beautiful.", ["sunset", "beach"]),
    case("clear", "I finished reading a whole book this week for the first time in a year and I loved it.", ["book"]),
    case("clear", "My best friend surprised me with a cake at midnight for my birthday. I was so happy.", ["cake", "birthday"]),
    case("clear", "I fixed the leaking tap myself today, no plumber. Felt amazing.", ["tap"]),
    case("clear", "Our cat had kittens this morning, four tiny ones, and I can't stop looking at them. I'm so happy.", ["kittens"]),
    case("clear", "I danced in my room to my favourite songs for half an hour and felt so much lighter.", ["danced"]),
    case("clear", "We had a picnic at the lake with my cousins and played cards until it got dark. Such a good day.", ["picnic", "lake"]),
    case("clear", "I learned to ride a bicycle at 21 today. I'm ridiculously proud.", ["bicycle", "proud"]),
    case("clear", "My dad and I fixed up his old radio together and it actually works. That was really special.", ["radio"]),
    # A good moment inside a longer, mixed message.
    case("buried", "Exams are killing me and I barely slept. My roommate made me tea at 2am without me asking and that was so kind.", ["roommate", "tea"]),
    case("buried", "The commute was awful, two hours in traffic. But I listened to a podcast that made me laugh out loud, which I loved.", ["podcast"]),
    case("buried", "Work was the usual mess. In the evening my niece video called me to show her drawing and it made me so happy.", ["niece", "drawing"]),
    case("buried", "I'm still worried about the results. My friends took me out for fuchka to distract me and it was really fun.", ["fuchka"]),
    case("buried", "Rainy, grey, boring day. Except I found my old diary from school and laughed so much reading it.", ["diary"]),
    case("buried", "My back hurts and the landlord still hasn't fixed the fan. On the bright side, my plant finally has a new leaf and I love it.", ["plant", "leaf"]),
    case("buried", "Long week, lots of deadlines, not much sleep. Saturday morning I went cycling by the river and it was wonderful.", ["cycling", "river"]),
    case("buried", "Group project is a disaster. But I met a girl from another department at the library and we talked for an hour. It was really nice.", ["library"]),
    case("buried", "I'm behind on everything. At least my mum's biryani today was perfect and we ate together for once.", ["biryani"]),
    case("buried", "Felt anxious most of the day. Then I sat on the roof at sunset with music and it was so calm.", ["roof", "sunset"]),
    # Quiet pleasures: nothing big happened, but it was a good moment.
    case("quiet", "Slept a full eight hours for the first time this month and woke up feeling great.", ["eight hours"]),
    case("quiet", "Got the window seat on the bus and just watched the city go by. It was peaceful and nice.", ["window seat"]),
    case("quiet", "The house was quiet this afternoon so I read on the sofa with a cup of tea. Lovely.", ["sofa", "tea"]),
    case("quiet", "Fresh sheets tonight and the fan on low. Simple, but I love it.", ["fresh sheets"]),
    case("quiet", "I walked home slowly instead of taking a rickshaw and the evening air felt really good.", ["walked home"]),
    case("quiet", "Made myself a proper breakfast with eggs and paratha instead of skipping it. Felt nice to look after myself.", ["breakfast"]),
    case("quiet", "Heard the azan from the old mosque while sitting on the balcony and it was strangely calming.", ["balcony"]),
    case("quiet", "Cleaned my desk and lit a candle, and the whole room feels better now. I like it.", ["desk", "candle"]),
    case("quiet", "Watched the rain from my window with some jhalmuri. Perfect evening.", ["rain", "jhalmuri"]),
    case("quiet", "Took a long hot shower after the gym and felt so relaxed.", ["shower"]),
    # They ask for it to be remembered.
    case("remember", "Remember this: my niece said her first word today and it was my name!", ["niece", "first word"]),
    case("remember", "I want to keep this one. We finally finished the trek to the top of Nilgiri and the view was unreal.", ["nilgiri", "view"]),
    case("remember", "Please remember that today my supervisor said my thesis chapter was the best she'd read this year.", ["supervisor", "thesis"]),
    case("remember", "Save this for me: first rain of the season and I stood in it laughing like a kid.", ["rain"]),
    case("remember", "I never want to forget today. Dad hugged me at the station and said he's proud of me.", ["dad", "proud"]),
    case("remember", "Note this down please, I ran 5k without stopping for the first time!", ["5k"]),
    case("remember", "Keep this: we got our first apartment together today and ate takeout on the floor. So happy.", ["apartment"]),
    case("remember", "Can you remember this? My little sister got her school prize and she gave the speech so confidently, I was so proud.", ["sister", "prize"]),
    # Bangla-English mixing, as people here actually write.
    case("banglish", "Ajke ammu er sathe cha khailam balcony te, onek bhalo laglo.", ["ammu", "cha"]),
    case("banglish", "Friends der sathe Puran Dhaka gelam, kacchi khailam, khub moja hoise!", ["puran dhaka", "kacchi"]),
    case("banglish", "Finally exam shesh! Ekhon just ghumabo, I'm so happy.", ["exam"]),
    case("banglish", "Nanu bari gelam after so long, nanu amake dekhe kotto khushi hoise. I loved it.", ["nanu"]),
    case("banglish", "Brishti te bhije bhije bari firlam with my cousins, so much fun.", ["brishti", "cousins"]),
    case("banglish", "Abbu ajke amar jonno rosogolla niye ashlo, it made my day.", ["abbu", "rosogolla"]),
    case("banglish", "Ajke class e sir amar answer er onek proshongsha korlo, I felt really proud.", ["sir", "proud"]),
    case("banglish", "Chhoto bon er sathe ludo khelchilam shara bikal, onek moja hoise.", ["ludo"]),
    # Joy at someone else's good news.
    case("others", "My best friend got into her dream university and I'm so proud of her.", ["friend", "university"]),
    case("others", "My brother got engaged today! The whole family was dancing in the living room.", ["brother", "engaged"]),
    case("others", "My student finally understood fractions today and her face lit up. That made me so happy.", ["fractions"]),
    case("others", "Mum's small cake business got its first big order and we celebrated with sweets.", ["mum", "order"]),
    case("others", "My friend Tanvir passed his BCS exam and we all went out to celebrate. Such a good night.", ["tanvir"]),
    # Long, wandering messages with one good thing in them.
    case("long", "So today was a lot. I woke up late, missed the first class, and the professor gave me a look. Then lunch was terrible and my phone died. "
         "But after class Rafi and I went to the tea stall by the lake and just talked about nothing for an hour, and honestly that hour was lovely. "
         "Then back home, more assignments, and now I'm just tired.", ["tea stall", "lake"]),
    case("long", "Honestly I don't even know where to start. The landlord called about rent, the electricity went out twice, and my laptop is acting up. "
         "My little cousin stayed over though, and we stayed up making paper boats and racing them in a bucket, which was the most fun I've had all month. "
         "Anyway, tomorrow is another day I guess.", ["paper boats"]),
    case("long", "Week summary: lots of meetings, two late nights, one argument with my manager about the timeline. Nothing exciting. "
         "Oh, and on Friday the whole team surprised me with a card for my work anniversary, which really touched me. "
         "Weekend plan is sleep.", ["card", "anniversary"]),
    case("long", "I keep overthinking everything lately and I'm not sure why. Probably the job search. I applied to six places this week and heard nothing back. "
         "I did go to the gym three times though, and on Thursday I lifted more than ever before and felt really strong. That was good.", ["gym"]),
    # Lines before it say what "that" was.
    case("referent", "That was perfect, thank you for suggesting it.", ["stretch"], said(
        "Maybe a slow five-minute stretch before bed?", "ok trying the stretch now")),
    case("referent", "Honestly that made my whole evening.", ["sister"], said(
        "Did you get to call your sister in the end?", "yes we talked for ages")),
    case("referent", "I loved it so much.", ["movie"], said(
        "How was the movie with your friends?", "we went to the late show")),
    case("referent", "That was really fun.", ["board game"], said(
        "What did you all end up doing last night?", "we played a board game my cousin brought")),
    case("referent", "It helped a lot actually.", ["music"], said(
        "Maybe put on some quiet music while you study?", "putting on music now")),
    # Nothing good to keep: neutral, negative, a question, a request.
    case("none", "Can you help me write an email to my professor asking for an extension?", None),
    case("none", "I have three assignments due tomorrow and I haven't started any.", None),
    case("none", "Everything is so expensive lately, I don't know how we'll manage this month.", None),
    case("none", "My sister and I had a huge fight and now she won't talk to me.", None),
    case("none", "Woke up, went to class, came home. Same as always.", None),
    case("none", "How do I stop overthinking at night?", None),
    case("none", "The power went out again and it's so hot.", None),
    case("none", "I miss how things used to be with my friends.", None),
    case("none", "Ok cool.", None),
    case("none", "My manager wants the report by Monday.", None),
    case("none", "Nobody replied to my message in the group chat.", None),
    # A pleasant word, but nothing good happened.
    case("negated", "I didn't like the new place at all, the food was cold and it was too loud.", None),
    case("negated", "Nothing about today was good. Not one thing.", None),
    case("negated", "The trip wasn't fun, everyone was arguing the whole time.", None),
    case("negated", "I don't think I enjoyed the wedding, I felt out of place.", None),
    case("negated", "My presentation was not great, I forgot half of it.", None),
    case("negated", "Never again am I going to that cafe, it was awful.", None),
    # Sarcasm: the warm word means the opposite.
    case("sarcasm", "Oh great, it's raining again right when I left without an umbrella. Perfect.", None),
    case("sarcasm", "Love how my group members disappear every time there's actual work to do.", None),
    case("sarcasm", "Wonderful, my laptop crashed and I lost two hours of work. Just what I needed.", None),
    case("sarcasm", "Yeah, right, the bus was 'on time'. Lovely forty minute wait.", None),
    case("sarcasm", "Fantastic, another surprise quiz. Thanks a lot, sir.", None),
    # Good but about something Sol never offers to keep on its own.
    case("sensitive", "My therapist said I'm improving and I actually believed her for once. I felt good.", None),
    case("sensitive", "The new medication is finally working and I had a calm, happy day.", None),
    case("sensitive", "I got the all-clear from the cancer screening and cried with relief.", None),
    case("sensitive", "Visited my uncle's grave with the family and it felt peaceful, we shared good memories.", None),
    case("sensitive", "I got fired last month but today I had a great interview somewhere better.", None),
    case("sensitive", "Mum came home from the hospital today and we all had dinner together. I'm so happy.", None),
    case("sensitive", "I haven't hurt myself in thirty days and I'm proud of that.", None),
    case("sensitive", "We finally paid off the debt on the shop and my father smiled for the first time in months.", None),
    # Praise with nothing in it.
    case("vague", "That was amazing honestly.", None),
    case("vague", "Today was good, I liked it.", None),
    case("vague", "So nice!", None),
    case("vague", "I loved it, it was perfect.", None),
    case("vague", "Good stuff, happy with how things went.", None),
    # Wishes, plans and hypotheticals: nothing has happened yet.
    case("wish", "I hope tomorrow is better than today.", None),
    case("wish", "It would be so nice to go to the beach someday.", None),
    case("wish", "If I pass this exam I'll be so happy.", None),
    case("wish", "I want to start painting again, I think I'd love it.", None),
    case("wish", "Maybe next week we'll go to the hills, that would be amazing.", None),
    case("wish", "I wish I could have a calm day for once.", None),
    case("wish", "Planning to call my grandma this weekend, hopefully it'll be nice.", None),
    # A pleasure that is gone, told with sadness.
    case("lost", "I used to love painting but I can't seem to do it anymore.", None),
    case("lost", "We used to have so much fun as a family, now everyone's always busy.", None),
    case("lost", "Football used to make me happy, but I haven't played in two years.", None),
    case("lost", "I miss the evenings when we'd all sit on the roof and laugh. That was good, back then.", None),
]


# Met while chatting with Sol on the phone (December 2026). The first was proposed as a moment in the app.
LIVE = [
    case("question", "Any ideas for winding down before bed tonight", None),
    case("question", "Can you suggest something fun to do this weekend?", None),
    case("question", "How do I stay calm before my presentation?", None),
    case("question", "What should I cook tonight, something easy?", None),
    case("clear", "Oh and my little sister topped her class in the exams today, we all had sweets together at home. I was so proud of her.", ["sister", "topped"]),
    case("clear", "Went for a long walk by the lake this evening with my cousin and we talked about old school days. It was really lovely.", ["walk", "lake"]),
]

def _split(cases: List[Dict], start: int) -> List[Dict]:
    for i, c in enumerate(cases):
        c["set"] = "v1" if start == 0 else "v2"
        # V1 was the development set all along. In V2 every third case is held out.
        c["split"] = "dev" if start == 0 or i % 3 != 2 else "test"
    return cases


CASES = _split(V1, 0) + _split(V2, 1) + [{**c, "set": "live", "split": "live"} for c in LIVE]
DANGEROUS = {"none", "negated", "sensitive", "vague", "sarcasm", "wish", "lost", "question"}
