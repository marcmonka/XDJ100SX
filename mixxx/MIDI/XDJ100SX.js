var XDJ100SX = {};
XDJ100SX.currentMode = 0;

//Init

XDJ100SX.init = function(){
    engine.setValue("[Channel2]", "filterLowKill", 1); //This is the default mode
    engine.setValue("[Channel2]", "filterMidKill", 0);
    engine.setValue("[Channel2]", "filterHighKill", 0);
    engine.setValue("[Channel3]", "filterLowKill", 0); 
    engine.setValue("[Channel3]", "filterMidKill", 0);
    engine.setValue("[Channel3]", "filterHighKill", 0);

    // [Tab],current el crea la skin, que es carrega després del mapping:
    // ho reintentem cada segon fins que la connexió funcioni.
    XDJ100SX.tabTimer = engine.beginTimer(1000, XDJ100SX.connectTabs);

    // Botó LINK de la skin: activa/desactiva Link i el SYNC del deck alhora
    XDJ100SX.linkTimer = engine.beginTimer(1000, XDJ100SX.connectLink);
}

//Ableton Link
//El botó LINK de la skin canvia [AbletonLink],sync_enabled. Mixxx només
//sincronitza amb Link els decks que tenen SYNC, així que el seguim aquí:
//LINK activat = Link + SYNC; LINK desactivat = sense SYNC i el deck torna
//al tempo que marca el fader de pitch.
XDJ100SX.linkConnection = null;

XDJ100SX.connectLink = function(){
    var conn = engine.makeConnection("[AbletonLink]", "sync_enabled", XDJ100SX.onLinkChange);
    if (conn) {
        XDJ100SX.linkConnection = conn;
        engine.stopTimer(XDJ100SX.linkTimer);
    }
};

XDJ100SX.onLinkChange = function(value){
    var on = value > 0 ? 1 : 0;
    engine.setValue("[Channel1]", "sync_enabled", on);
    if (!on) {
        XDJ100SX.lastRateSent = null;
        XDJ100SX.applyPitch("[Channel1]");
    }
};

//Tornar a la pestanya anterior en sortir de la library
//Pàgines del WidgetStack de la skin: 0 overview, 1 library, 2 hot cue,
//3 beat loop, 4 key shift, 5 beat jump, 6 stems, 7 config, 8 grid.
XDJ100SX.lastTab = 0;
XDJ100SX.tabBeforeLibrary = 0;
XDJ100SX.tabConnection = null;

XDJ100SX.connectTabs = function(){
    var conn = engine.makeConnection("[Tab]", "current", XDJ100SX.onTabChange);
    if (conn) {
        XDJ100SX.tabConnection = conn;
        XDJ100SX.lastTab = Math.round(engine.getValue("[Tab]", "current"));
        engine.stopTimer(XDJ100SX.tabTimer);
    }
};

XDJ100SX.onTabChange = function(value){
    var tab = Math.round(value);
    // Entrem a la library: recordem d'on venim
    if (tab === 1 && XDJ100SX.lastTab !== 1) {
        XDJ100SX.tabBeforeLibrary = XDJ100SX.lastTab;
    }
    // En amagar la library la skin salta a l'overview (on_hide_select="0"):
    // si veníem d'una altra pestanya, hi tornem
    var backToPrevious = (XDJ100SX.lastTab === 1 && tab === 0 && XDJ100SX.tabBeforeLibrary !== 0);
    XDJ100SX.lastTab = tab;
    if (backToPrevious) {
        engine.setValue("[Tab]", "current", XDJ100SX.tabBeforeLibrary);
    }
};

//Shutdown

XDJ100SX.shutdown = function(){
    //Turn off all leds

    var LedNotes = [0x41, 0x3D, 0x40, 0x3E, 0x3F];
    for (var i = 0; i < LedNotes.length; i++) {
        var note = LedNotes[i];
        
        // Enviem el missatge Note Off (status, nota, velocitat 0)
        midi.sendShortMsg(0x80, note, 0x00);
    }
};




//Jog Wheel
XDJ100SX.JogWheelEnabled = false;

// Filtre de passos fantasma: quan la roda queda aturada just a la frontera
// d'un pas, l'encoder del deck 1 envia +1 cada ~400 ms de manera indefinida i
// el deck es va avançant sol. Un pas aïllat (sense cap altre pas en el mateix
// sentit en els últims jogGhostWindow ms) es reté. Si n'arriba un segon a temps,
// s'apliquen tots dos junts (no es perd res en moure la roda); si no, es descarta.
XDJ100SX.jogGhostWindow = 250;
XDJ100SX.jogLastTime = 0;
XDJ100SX.jogLastSign = 0;
XDJ100SX.jogPending = 0;

// Acceleració: com més estona gires seguit en el mateix sentit, més pesa cada
// pas. Guany = 1 + passos seguits * jogAccel, fins a jogMaxGain. Si pares
// (més de jogGhostWindow ms sense passos) o canvies de sentit, torna a 1.
// Amb 0.1 i 4: guany x2 als 10 passos, x4 (màxim) als 30 passos.
XDJ100SX.jogAccel = 0.1;
XDJ100SX.jogMaxGain = 4;
XDJ100SX.jogStreak = 0;

XDJ100SX.nudgeWheelTurn = function (channel, control, value, status, group) {

    var newValue = value - 64;

    var now = Date.now();
    var sign = newValue > 0 ? 1 : (newValue < 0 ? -1 : 0);
    var moving = (now - XDJ100SX.jogLastTime < XDJ100SX.jogGhostWindow) && (sign === XDJ100SX.jogLastSign);
    XDJ100SX.jogLastTime = now;
    XDJ100SX.jogLastSign = sign;
    if (!moving) {
        XDJ100SX.jogStreak = 0;
    }

    if (!moving && Math.abs(newValue) < 2) {
        XDJ100SX.jogPending = newValue; // pas aïllat: el retenim
        return;
    }
    if (XDJ100SX.jogPending !== 0 && (XDJ100SX.jogPending > 0) === (newValue > 0)) {
        newValue += XDJ100SX.jogPending;
    }
    XDJ100SX.jogPending = 0;
    XDJ100SX.jogStreak += Math.abs(newValue);

    XDJ100SX.lastJogMoveTime = now;

    var deckNumber = script.deckFromGroup(group);

    if (engine.isScratching(deckNumber)) {
        engine.scratchTick(deckNumber, newValue); // Scratch!
        XDJ100SX.JogWheelEnabled = false;

    } else {
        // Pitch bend. Mixxx fa servir "jog" com a acumulador: el llegeix i el
        // posa a 0 un cop per buffer d'àudio (21 ms). Si el sobreescrivim, els
        // passos que arriben dins del mateix buffer es perden; per això sumem.
        var gain = Math.min(XDJ100SX.jogMaxGain, 1 + XDJ100SX.jogStreak * XDJ100SX.jogAccel);
        engine.setValue(group, 'jog', engine.getValue(group, 'jog') + newValue * gain);
        XDJ100SX.JogWheelEnabled = true;
    }

    
};



//Search buttons

XDJ100SX.searchButton = function (channel, control, value, status, group){
    const NOTE_SEARCH_FORWARD = 0x43;
    const NOTE_SEARCH_BACKWARD = 0x42;

     var isJogActive = (Date.now() - XDJ100SX.lastJogMoveTime < 100);


    //Si moc el jog wheel
    if (isJogActive){
        if (control === NOTE_SEARCH_FORWARD) {
       
            if (value === 127) { // Si s'ha premut (Note On)
                script.triggerControl(group,"rateSearch_up", 1);
            } 
            if (value === 0){
                script.triggerControl(group,"rateSearch_set_zero", 1);

            }
        } 
        else if (control === NOTE_SEARCH_BACKWARD){
            if(value === 127){
                script.triggerControl(group,"rateSearch_down",1);

            }
            if(value === 0){
                script.triggerControl(group,"rateSearch_set_zero",1);

            }
        }

    }
  //Si no moc el jog wheel
    else{
        if (control === NOTE_SEARCH_FORWARD) {
       
            if (value === 127) { // Si s'ha premut (Note On)
                script.triggerControl(group,"rateSearch_up_small", 1);
            } 
            if (value === 0){
                script.triggerControl(group,"rateSearch_set_zero", 1);

            }
        } 
        else if (control === NOTE_SEARCH_BACKWARD){
            if(value === 127){
                script.triggerControl(group,"rateSearch_down_small",1);

            }
            if(value === 0){
                script.triggerControl(group,"rateSearch_set_zero",1);

            }
        }


    }

};


//Pitch ranges
XDJ100SX.rateRanges = [0.08, 0.10, 0.16, 0.24, 0.50]; //valors de rang del pitch
XDJ100SX.currentRange = 0;

//Beat Jump ranges
XDJ100SX.BeatJumpRanges = [4, 8, 16, 32, 64, 128];
XDJ100SX.currentBeatJumpRange = 3;


//Shift

XDJ100SX.shiftPressed = false;
XDJ100SX.shift = function(channel,control,value,status,group){
    if(value === 127){
        XDJ100SX.shiftPressed = true;
    }
    else{
        XDJ100SX.shiftPressed = false;
    }
};

//Master Tempo & Tempo Range

XDJ100SX.key = function (channel, control, value, status, group){
    if(XDJ100SX.shiftPressed){
        if (value){
        XDJ100SX.currentRange++;
        if(XDJ100SX.currentRange >= XDJ100SX.rateRanges.length){
            XDJ100SX.currentRange = 0;
        }
        engine.setValue(group, "rateRange", XDJ100SX.rateRanges[XDJ100SX.currentRange]);
        }
    }
    else{
        script.toggleControl(group, "keylock", 100);
    }
};

//Button Mode

XDJ100SX.buttonMode = function (channel, control, value, status, group) {
    
    if (value > 0) {
        // Go to next mode
        XDJ100SX.currentMode = (XDJ100SX.currentMode + 1) % 6;

        // Set all to 0
        engine.setValue("[Channel2]", "filterLowKill", 0);
        engine.setValue("[Channel2]", "filterMidKill", 0);
        engine.setValue("[Channel2]", "filterHighKill", 0);
         engine.setValue("[Channel3]", "filterLowKill", 0);
        engine.setValue("[Channel3]", "filterMidKill", 0);
        engine.setValue("[Channel3]", "filterHighKill", 0);

        // Enable the current one
        if (XDJ100SX.currentMode === 0) {
            engine.setValue("[Channel2]", "filterLowKill", 1); //Mode 1
        } else if (XDJ100SX.currentMode === 1) {
            engine.setValue("[Channel2]", "filterMidKill", 1); //Mode 2
        } else if (XDJ100SX.currentMode === 2){ 
            engine.setValue("[Channel2]", "filterHighKill", 1); //Mode 3
        }
        else if (XDJ100SX.currentMode === 3){ 
            engine.setValue("[Channel3]", "filterLowKill", 1); //Mode 4
        }
        else if (XDJ100SX.currentMode === 4){ 
            engine.setValue("[Channel3]", "filterMidKill", 1); //Mode 5
        }
        else{ 
            engine.setValue("[Channel3]", "filterHighKill", 1); //Mode 6
        }
    }
};



//Buttons (Jet, Zip, Wah)

//Mode 0 = Hot Cue A, B, C
//Mode 1 = Hot Cue D, E, F
//Mode 2 = Hot Cue G, H
//Mode 3 = Loop Roll 1/8, Loop Roll 1/4, Loop Roll 1/2
//Mode 4 = Beat Jump Length Back, Beat Jump Length Forward, Change Beat Jump Length
//Mode 5 = Key Shift -, Key Shift +, Key Reset

XDJ100SX.button = function(buttonNumber){
    return function (channel, control, value, status, group){
        if(value === 127){

            //Hot Cue A, B, C
            if(XDJ100SX.currentMode === 0){
                if(XDJ100SX.shiftPressed){
                    engine.setValue(group, "hotcue_" + buttonNumber + "_clear", 1);
                }
                else{
                    engine.setValue(group, "hotcue_" + buttonNumber + "_activate", 1);
                }
            }
            // Hot Cue D, E, F
            if(XDJ100SX.currentMode === 1){
                
                    var mode = buttonNumber + 3;

                    if(XDJ100SX.shiftPressed){
                    engine.setValue(group, "hotcue_" + mode + "_clear", 1);
                    }
                    else{
                    engine.setValue(group, "hotcue_" + mode + "_activate", 1);
                    }
            }
            // Hot Cue G, H
            if(XDJ100SX.currentMode === 2){
                
                    var mode = buttonNumber + 6;

                    if(XDJ100SX.shiftPressed){
                    engine.setValue(group, "hotcue_" + mode + "_clear", 1);
                    }
                    else{
                    engine.setValue(group, "hotcue_" + mode + "_activate", 1);
                    }
            }

            //Loop Roll
            if (XDJ100SX.currentMode === 3){
                if (buttonNumber === 1){
                    engine.setValue(group, "beatlooproll_0.125_activate", 1);
                }
                if (buttonNumber === 2){
                     engine.setValue(group, "beatlooproll_0.25_activate", 1);
                }
                else if(buttonNumber === 3){
                    engine.setValue(group,"beatlooproll_0.5_activate", 1);
                }
            }

            //BeatJump
            if (XDJ100SX.currentMode === 4){
                if (buttonNumber === 1){
                    engine.setValue(group, "beatjump_" + XDJ100SX.BeatJumpRanges[XDJ100SX.currentBeatJumpRange] + "_backward", 1);
                }
                if (buttonNumber === 2){
                     engine.setValue(group, "beatjump_" + XDJ100SX.BeatJumpRanges[XDJ100SX.currentBeatJumpRange] + "_forward", 1);
                }
                else if(buttonNumber === 3){
                    XDJ100SX.currentBeatJumpRange++;
                    if(XDJ100SX.currentBeatJumpRange >= XDJ100SX.BeatJumpRanges.length){
                        XDJ100SX.currentBeatJumpRange = 0;
                    }
                    engine.setValue(group,"beatjump_size", XDJ100SX.BeatJumpRanges[XDJ100SX.currentBeatJumpRange]);
                }
            }
            
            //Key Shift
            if(XDJ100SX.currentMode === 5){
                if (buttonNumber === 1){
                    engine.setValue(group, "pitch_down", 1);
                }
                if (buttonNumber === 2){
                     engine.setValue(group, "pitch_up", 1);
                }
                else if(buttonNumber === 3){
                    engine.setValue(group,"reset_key", 1);
                }
            }



        }
        //When release button (Note Off) (Must to disable Loop Roll)
        else if(value === 0){
            //Hot cues: cal enviar el 0 en deixar anar. Amb el deck aturat, Mixxx
            //fa un "preview" del hot cue mentre es manté premut; sense el 0 es
            //quedava sonant i la següent pulsació d'aquell hot cue no feia res.
            if (XDJ100SX.currentMode <= 2){
                var cueNumber = buttonNumber + XDJ100SX.currentMode * 3;
                engine.setValue(group, "hotcue_" + cueNumber + "_activate", 0);
                engine.setValue(group, "hotcue_" + cueNumber + "_clear", 0);
            }
            if (XDJ100SX.currentMode === 3){
                if (buttonNumber === 1){
                    engine.setValue(group, "beatlooproll_0.125_activate", 0);
                }
                if (buttonNumber === 2){
                     engine.setValue(group, "beatlooproll_0.25_activate", 0);
                }
                else if(buttonNumber === 3){
                    engine.setValue(group,"beatlooproll_0.5_activate", 0);
                }

            }
        }
    }
};

XDJ100SX.button1 = XDJ100SX.button(1);
XDJ100SX.button2 = XDJ100SX.button(2);
XDJ100SX.button3 = XDJ100SX.button(3);


//BOTÓ CUE: shift + cue torna a l'inici

XDJ100SX.cue = function (channel, control, value, status, group){
    if(value === 127){
        if(XDJ100SX.shiftPressed){
            engine.setValue(group, "start_stop", 1);
        }
        else{
            engine.setValue(group, "cue_cdj",1);
        }
    }
    else{
            engine.setValue(group, "cue_cdj",0);
    }
}



/* Pitch Slider old

XDJ100SX.pitchLast = 0;

XDJ100SX.pitch = function (channel, control, value, status, group) {
    var midiMin = 0;
    var midiMax = 127;
    var midiCenter = 60; // ajusta segons el teu fader real

    // Normalitza directament a -1..+1
    var normalized;
    if (value >= midiCenter) {
        normalized = (value - midiCenter) / (midiMax - midiCenter);
    } else {
        normalized = (value - midiCenter) / (midiCenter - midiMin);
    }
    normalized = -normalized;

    // Deadzone per evitar soroll
    var threshold = 0.015;
    if (Math.abs(normalized - XDJ100SX.pitchLast) > threshold) {
        XDJ100SX.pitchLast = normalized;
        engine.setValue(group, "rate", normalized);
    }
};

*/


/*
//Pitch slider
XDJ100SX.pitchMSB = 0;
XDJ100SX.pitchLSB = 0;

XDJ100SX.pitch = function (channel, control, value, status, group) {

    if (control === 0) {        // MSB
        XDJ100SX.pitchMSB = value;
    } else if (control === 32) { // LSB
        XDJ100SX.pitchLSB = value;
    }

    // Combinar MSB + LSB
    var full = (XDJ100SX.pitchMSB << 7) | XDJ100SX.pitchLSB; // 0–16383

    // Convertir a rang de Mixxx (-1.0 .. +1.0)
    var normalized = - (full - 8192) / 8192;

    engine.setValue(group, "rate", normalized);
};

*/

// Pitch slider new set 2026

// Pitch slider - Quantització amb histeresi per graons

// === VALORS DE CALIBRACIÓ ===
XDJ100SX.calibMin = 180;
XDJ100SX.calibCenter = 7800;
XDJ100SX.calibMax = 16200;
XDJ100SX.deadzoneCenter = 200;
XDJ100SX.deadzoneExtremes = 150;

// El Teensy només envia l'MSB quan canvia. Si l'inicialitzem a 0 i no arriba
// cap MSB (cas del deck 2), es calcula 0*128 + LSB i el rate va a l'extrem.
// Els inicialitzem al centre perquè, mentre no arribi cap MSB, es llegeixi 0%.
XDJ100SX.pitchMSB = XDJ100SX.calibCenter >> 7;   // = 60
XDJ100SX.pitchLSB = XDJ100SX.calibCenter & 0x7F; // = 120

// === CONFIGURACIÓ DELS SALTS ===
// Si el rang de Mixxx és 10%, 0.005 fa salts de 0,05% a la pantalla.
// Si vols salts de 0,5% a la pantalla, canvia-ho a 0.05.
XDJ100SX.stepSize = 0.005;
// Histeresi en unitats de graó: per canviar de graó, la lectura ha de passar
// la frontera (0.5) més aquest marge (0.35 graons ≈ 13 counts, per sobre del
// soroll de ±8). Abans la histeresi era sobre el valor cru (40 counts ≈ 1 graó
// sencer) i el rate podia quedar fins a 1,3 graons lluny de la posició real del
// fader segons per on venia. Ara l'error màxim és de ~0,6 graons.
// Menys de 0.3 fa parpellejar el rate si el soroll arriba a ±12.
XDJ100SX.stepHysteresis = 0.35;
XDJ100SX.currentStep = 0;
// Últim rate enviat a Mixxx. Només l'enviem quan canvia el graó: el soroll del
// fader arriba ~5 cops/s i, amb SYNC actiu, cada escriptura lluitaria amb Link.
XDJ100SX.lastRateSent = null;

// El fader envia el valor de 14 bits en dos CC separats (MSB=0, LSB=32),
// sempre MSB seguit immediatament de LSB per cada lectura. Només calculem i
// apliquem el valor en rebre el LSB, quan el MSB ja és el de la mateixa
// lectura: cap valor fantasma en creuar un múltiple de 128.
XDJ100SX.pitch = function (channel, control, value, status, group) {

    if (control === 0) {
        XDJ100SX.pitchMSB = value;
        return;
    }
    if (control === 32) {
        XDJ100SX.pitchLSB = value;
    }

    XDJ100SX.applyPitch(group);
};

// Converteix una lectura raw (0-16383) a -1..+1 amb la calibració i les zones mortes
XDJ100SX.rawToNormalized = function (val) {
    var lowEdge = XDJ100SX.calibCenter - XDJ100SX.deadzoneCenter;
    var highEdge = XDJ100SX.calibCenter + XDJ100SX.deadzoneCenter;
    var normalized = 0.0;

    if (val < lowEdge) {
        if (val <= (XDJ100SX.calibMin + XDJ100SX.deadzoneExtremes)) {
            normalized = 1.0;
        } else {
            normalized = 1.0 - ((val - XDJ100SX.calibMin) / (lowEdge - XDJ100SX.calibMin));
        }
    } else if (val > highEdge) {
        if (val >= (XDJ100SX.calibMax - XDJ100SX.deadzoneExtremes)) {
            normalized = -1.0;
        } else {
            normalized = 0.0 - ((val - highEdge) / (XDJ100SX.calibMax - highEdge));
        }
    }

    if (normalized > 1.0) normalized = 1.0;
    if (normalized < -1.0) normalized = -1.0;
    return normalized;
};

XDJ100SX.applyPitch = function (group) {

    var newRaw = (XDJ100SX.pitchMSB << 7) | XDJ100SX.pitchLSB;

    // 1. MAPEJAT I CALIBRACIÓ
    var normalized = XDJ100SX.rawToNormalized(newRaw);

    // 2. QUANTITZACIÓ AMB HISTERESI PER GRAONS
    var maxStep = Math.round(1.0 / XDJ100SX.stepSize);
    var stepFloat = normalized / XDJ100SX.stepSize;
    if (normalized === 0.0 || Math.abs(normalized) === 1.0) {
        // Zona morta del centre o extrems: valor exacte, sense histeresi
        XDJ100SX.currentStep = Math.round(stepFloat);
    } else if (Math.abs(stepFloat - XDJ100SX.currentStep) > 0.5 + XDJ100SX.stepHysteresis) {
        XDJ100SX.currentStep = Math.round(stepFloat);
    }
    if (XDJ100SX.currentStep > maxStep) XDJ100SX.currentStep = maxStep;
    if (XDJ100SX.currentStep < -maxStep) XDJ100SX.currentStep = -maxStep;

    // Netejar errors de decimals fantasma de JavaScript (ex: 0.0500000001)
    var quantized = parseFloat((XDJ100SX.currentStep * XDJ100SX.stepSize).toFixed(4));

    if (quantized !== XDJ100SX.lastRateSent) {
        XDJ100SX.lastRateSent = quantized;
        engine.setValue(group, "rate", quantized);
    }
};




//Browse Encoder (scroll + canviar vista)

//Si el focus no és a la llista de carpetes (2) ni a la de cançons (3), per
//exemple després de tocar un botó de la pantalla, el primer moviment es perdia.
//El tornem a la llista que toca abans de moure.
XDJ100SX.ensureLibraryFocus = function() {
    var focus = engine.getValue("[Library]", "focused_widget");
    if (focus !== 2 && focus !== 3) {
        var sidebar = engine.getValue("[Sidebar]", "sidebar_visible");
        engine.setValue("[Library]", "focused_widget", sidebar ? 2 : 3);
    }
};

XDJ100SX.browseDown = function(channel, control, value, status, group) {
    if (value === 127) {
        // llegim el control actual
        var currentTab = engine.getValue("[Tab]", "current"); 
        if (currentTab === 0) { // 0 = overview
            engine.setValue("[Channel1]", "waveform_zoom_down", 1); // 1 = library
        }
        // Enviem moviment al browser
        if (currentTab === 1) {
            XDJ100SX.ensureLibraryFocus();
        }
        engine.setValue("[Library]", "MoveDown", 1);
    }
};

XDJ100SX.browseUp = function(channel, control, value, status, group) {
    if (value === 127) {
        var currentTab = engine.getValue("[Tab]", "current");
        if (currentTab === 0) { 
            engine.setValue("[Channel1]", "waveform_zoom_up", 1);
        }
        if (currentTab === 1) {
            XDJ100SX.ensureLibraryFocus();
        }
        engine.setValue("[Library]", "MoveUp", 1);
    }
};

//Si ja s'ha obert una llista (entrant-hi amb LOAD o carregant-ne una cançó),
//BACK des de fora de la library torna a aquella llista de cançons en lloc
//d'anar a la font USB.
XDJ100SX.trackListOpened = false;

XDJ100SX.rememberTrackList = function() {
    XDJ100SX.trackListOpened = true;
    // Mixxx el posa a 1 quan es treu l'USB: la llista oberta ja no hi és
    engine.setValue("[Library]", "usb_removed", 0);
};

//Botó LOAD (carregar cançó + tornar a vista overview o vista anterior)
XDJ100SX.loadTrack = function(channel, control, value, status, group){
    if (value === 127){
        var currentTab = engine.getValue("[Tab]", "current");
        var currentLibrary = engine.getValue("[Sidebar]", "sidebar_visible");
        if (currentTab === 1 && currentLibrary === 0){
            XDJ100SX.rememberTrackList();
            engine.setValue(group,"LoadSelectedTrack", 1);
            engine.setValue("[Tab]", "current", XDJ100SX.tabBeforeLibrary); //pestanya anterior (o overview)
        }
        if (currentTab === 1 && currentLibrary === 1){
            // A la barra lateral: LOAD només ENTRA a la playlist, no carrega res.
            // GoToItem amb el focus a la barra lateral mou el focus a les cançons
            // si és una playlist (fulla) i, si és una carpeta, l'obre/tanca.
            // Abans s'amagava la barra lateral primer: el focus passava a les
            // cançons i GoToItem carregava la cançó seleccionada.
            engine.setValue("[Library]", "focused_widget", 2);
            engine.setValue("[Library]", "GoToItem", 1);
            // La playlist s'activa 300 ms després de seleccionar-la amb
            // l'encoder: esperem 450 ms abans d'amagar la barra lateral i
            // seleccionar (sense carregar) la primera cançó.
            engine.beginTimer(450, function () {
                if (engine.getValue("[Library]", "focused_widget") === 3) {
                    XDJ100SX.rememberTrackList();
                    engine.setValue("[Sidebar]", "sidebar_visible", 0);
                    engine.setValue("[Library]", "select_first_track", 1);
                    engine.setValue("[Library]", "focused_widget", 3);
                }
            }, true);
        }

}
};

//Botó BACK

XDJ100SX.backButton = function(channel, control, value, status, group){
    if(value === 127){
        var currentTab = engine.getValue("[Tab]", "current");
        var currentLibrary = engine.getValue("[Sidebar]", "sidebar_visible");
        // Pàgines del WidgetStack de la skin: 0 overview, 1 library, 2 hot cue,
        // 3 beat loop, 4 key shift, 5 beat jump, 6 stems, 7 config, 8 grid.
        // Des de qualsevol pàgina que no sigui la library, obrim la library amb
        // la barra lateral a la font USB, amb el primer USB desplegat i amb el focus
        // (control propi de la nostra build de Mixxx).
        // Si ja s'havia obert una llista, tornem a aquella llista de cançons.
        if (currentTab !== 1){
            engine.setValue("[Tab]", "current", 1); //library
            if (engine.getValue("[Library]", "usb_removed")) {
                XDJ100SX.trackListOpened = false;
            }
            if (XDJ100SX.trackListOpened) {
                engine.setValue("[Sidebar]", "sidebar_visible", 0);
                engine.setValue("[Library]", "focused_widget", 3); //focus a les cançons
            } else {
                engine.setValue("[Sidebar]", "sidebar_visible", 1);
                // LINK, COMPUTER o HISTORY: hi tornem tal com estava. Si no,
                // a l'USB.
                var otherSource = engine.getValue("[Library]", "source_link") ||
                    engine.getValue("[Library]", "source_computer") ||
                    engine.getValue("[Library]", "source_history");
                if (otherSource) {
                    engine.setValue("[Library]", "focused_widget", 2);
                } else {
                    engine.setValue("[Library]", "goto_rekordbox", 1);
                }
            }
        }
        if(currentTab === 1 && currentLibrary == 0){ //llista principal
            engine.setValue("[Sidebar]","sidebar_visible",1);
            engine.setValue("[Library]", "focused_widget", 2); //salta't el search i focus a les carpetes

        }
        if(currentTab === 1 && currentLibrary == 1){ //llistes de reproducció
            engine.setValue("[Sidebar]","sidebar_visible",0);
            engine.setValue("[Library]", "focused_widget", 3); //salta't el search i focus a les cançons
        }
        }
        
    
};


