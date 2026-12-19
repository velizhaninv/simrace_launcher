using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using System.Globalization;
using System.Text;

// Keep original spans. Never serialize a game's object graph.
public sealed class Fields {
    public readonly Dictionary<string,string> Values = new Dictionary<string,string>();
    readonly Dictionary<string,int> offsets = new Dictionary<string,int>();
    readonly string text, id;
    int pos;
    string wheel;
    static readonly Regex scalar = new Regex(@"\A(?:true|false|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)\z",RegexOptions.CultureInvariant);
    static readonly Regex token = new Regex(@"\G\s*(""(?:[^""\\\x00-\x1F]|\\(?:[""\\/bfnrt]|u[0-9a-fA-F]{4}))*""|[{}\[\],:]|true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)");
    static readonly Dictionary<string,HashSet<string>> rules = new Dictionary<string,HashSet<string>>();
    static void Allow(string file,string group,string names){
        rules.Add(file+"/"+group,new HashSet<string>(names.Split(' ')));
    }
    static Fields(){
        Allow("ira","Audio","masterVolumedB");
        Allow("ira","Force Feedback","steeringDampingFactor steeringDampingMaxPercent steeringDampingParkedMaxPercent steeringFFBSmooth steeringForceParkedPct");
        Allow("ira","SplitsDeltas","deltaBarDisplayDeltabar deltaBarDisplayLaps deltaBarDisplayLapsTA deltaBarDisplayRefCar deltaBarRangeOval deltaBarRangeRoad");
        Allow("ira","System Meters","showFPSAndOtherMeters meterTypeSteering");
        Allow("irv","Drive Screen","UIOffsetBottomPct VirtualMirrorSize");
        Allow("irv","Graphics Options","DynamicShadowMaps ShadowDetail VirtualMirrors MaxCockpitMirrors MirrorDetail ParticleDetail WeekendDetail FoliageDetail ObjectDetail GrandstandDetail CrowdDetail PitObjectDetail CarDetail ParticlesSoft ParticlesFullRes");
        Allow("acff","STEER","FF_GAIN FILTER_FF");
        Allow("acff","FF_ENHANCEMENT","ABS CURBS ROAD SLIPS");
        Allow("acff","FF_ENHANCEMENT_2","UNDERSTEER");
        Allow("acff","FF_TWEAKS","CENTER_BOOST_GAIN CENTER_BOOST_RANGE MIN_FF");
        Allow("aca","LEVELS","BRAKES DIRT_BOTTOM ENGINE MASTER MUSIC OPPONENTS SURFACES TRANSMISSION TYRES UISOUNDS WIND");
        Allow("aca","LEVELS_EXT","CAR_COMPONENTS TRACK WEATHER WIPERS");
        Allow("acv","VIDEO","AAQUALITY AASAMPLES ANISOTROPIC FPS_CAP_MS SHADOW_MAP_SIZE VSYNC");
        Allow("acv","ASSETTOCORSA","WORLD_DETAIL HIDE_ARMS HIDE_STEER LOCK_STEER");
        Allow("acv","CUBEMAP","FACES_PER_FRAME FARPLANE SIZE");
        Allow("acv","EFFECTS","FXAA MOTION_BLUR RENDER_SMOKE_IN_MIRROR SMOKE");
        Allow("acv","MIRROR","HQ SIZE");
        Allow("acv","POST_PROCESS","DOF ENABLED FXAA GLARE HEAT_SHIMMER QUALITY RAYS_OF_GOD");
        Allow("acv","SATURATION","LEVEL");
        Allow("ach","GUI","ALLOW_OVERLAPPING_FORMS SHOW_SECTORS");
        Allow("ach","TIME_DIFFERENCE","IS_ACTIVE POS_Y");
        Allow("ach","DRIVER_NAME_DISPLAYER","IS_ACTIVE");
        Allow("ach","VIRTUAL_MIRROR","ACTIVE");
        Allow("ach","OVERLAY_LEADERBOARD","ACTIVE VERTICAL");
        Allow("ach","DAMAGE_DISPLAYER","IS_ACTIVE");
        Allow("ach","PIT_INDICATOR","ONLY_IN_PITLINE");
        Allow("etv","","r_far_shadow_disable r_mirror_scale_y r_mirror_scale_x r_scale_y r_scale_x r_cloud_shadows r_interior_shadow r_fake_shadows r_sun_shadow_texture_size r_sun_shadow_quality r_mirror_group r_mirror_view_distance r_deferred_mirrors g_reflection_scale r_imgui_scale r_vsync r_ssao r_sunshafts r_color_saturation r_dof r_hdr r_mlaa r_anisotropy_factor");
        Allow("eth","","g_hud_speed_warning g_hud_speed_limit g_hud_notifications_keep_hidden g_mirrors_keep_hidden g_mirrors_visibility_setup g_mirrors");
        Allow("eta","","s_cbeffects_volume s_voiceover_volume s_intro_music_volume s_ui_music_volume s_ui_volume s_navigation_volume s_music_volume s_radio_volume s_interior_volume s_ambient_volume s_world_volume s_traffic_volume s_trailer_volume s_truck_noise_volume s_truck_effects_volume s_truck_turbo_volume s_truck_exhaust_volume s_truck_engine_volume s_master_volume");
        Allow("etff","","c_ff_enabled c_ff_gain c_ff_hi_spd c_ff_lo_spd c_ff_fricton c_ff_engine c_ff_surface c_ff_bumps c_ff_collis c_ff_gearbox c_ff_undrstr c_ff_assist");
        Allow("ccff","wheel","forceFeedbackGain dynamicDamping roadEffects minDamper damperGain minimumForceFeedback");
        Allow("ccm","audio","main engineExt engineInt wheel wind environment damage comms startingComms spotter music opponent gui video bodywork");
        foreach(string g in new[]{"graphicOptions","customGraphicOptions"})
            Allow("ccm",g,"resolutionQuality viewDistanceQuality antiAliasingQuality shadowQuality postProcessQuality textureQuality effectsQuality foliageQuality mirrorQualityLevel mirrorFramerateCap maxCarsVisible isAATemporal aACustom mirrorDistance advancedSharpenFilter materialsQuality temporalUpsampling volumetricFog bloomLevel bloomQuality mirrorsResolution foliageLodQuality carLODSet hLODEnabled shadowDistanceQuality frameLimit isMBlurEnabled motionBlurLevel colorSaturation sharpen cameraDirtLevel whiteBalance imageExposureGain imageContrast fpsCapUI useLegacyTonemapper contactShadows dLSSEnable dLSSQuality dLSSSharpness tAAGen5 aMDFSREnable aMDFSRQuality aMDFSRSharpness");
        Allow("cch","","safezoneLeft safezoneTop safezoneRight safezoneBottom defaultHUDPage newOverlayHUDPage raceNotificationsVisible ratingWidgetVisible ratingWidgetPracticeFocus ratingSensitiveWidgetVisibility basicCarInfoVisible fPSVisible electronicsVisible hotlapStandingVisible laptimeInfo01Visible leaderboardVisible trackMapVisible raceDirectorInvestigationVisible raceRealtimeStandingVisible raceStandingVisible radarVisible sessionInfoVisible tyreTemps01Visible timeLeftWidgetVisible wrongWayVisible virtualMirrorVisible serverStatsVisible proximityIndicatorsVisible useMPH greenLightsVisible showDriverNamePlates chatPopupOnMessage chatMaxMessageCount chatShowTimestamps chatFadeoutSeconds communicationPanelVisible communicationPanelMinPriority communicationPanelMaxVisibleTotal communicationPanelMaxVisibleSticky communicationPanelMaxVisibleNormal communicationPanelInCenter overallHUDScale pitInfoAlwaysVisible lightIndicators cameraSetNameLabel lastMfdScreen autoSwitchPitMFD realtimeStandingPitFilter");
    }
    void Add(string group,string name,string value,int index){
        HashSet<string> allowed;
        if(!rules.TryGetValue(id+"/"+group,out allowed)||!allowed.Contains(name))return;
        if(!scalar.IsMatch(value))throw new FormatException(id+" / "+name);
        string key=group+"/"+name;
        Values.Add(key,value); offsets.Add(key,index);
    }
    string Next(){
        Match m=token.Match(text,pos);
        if(!m.Success)throw new FormatException("JSON @"+pos);
        pos=m.Index+m.Length; return m.Groups[1].Value;
    }
    void Parse(string path,string t,int depth){
        if(depth>80)throw new FormatException("JSON");
        if(t=="{"||t=="["){
            bool obj=t=="{";
            string end=obj?"}":"]", item=Next();
            if(item==end)return;
            int n=0;
            var seen=new HashSet<string>();
            while(true){
                string key=(n++).ToString();
                if(obj){
                    if(item[0]!='"'||Next()!=":")throw new FormatException("JSON");
                    key=Regex.Unescape(item.Substring(1,item.Length-2).Replace(@"\/","/"));
                    if(!seen.Add(key))throw new FormatException("JSON: "+key);
                    item=Next();
                }
                Parse(path+"/"+key.Replace("~","~0").Replace("/","~1"),item,depth+1);
                string sep=Next();
                if(sep==end)return;
                if(sep!=",")throw new FormatException("JSON");
                item=Next();
            }
        }
        if(t[0]!='"'&&t!="null"&&!scalar.IsMatch(t))throw new FormatException("JSON");
        int cut=path.LastIndexOf('/');
        if(cut<0)throw new FormatException("JSON");
        string group=cut==0?"":path.Substring(1,cut-1), name=path.Substring(cut+1);
        if(id=="ccff"){
            if(wheel==null && name=="productName" && Regex.IsMatch(group,@"^commandDevices/[0-9]+$") && t=="\"MOZA R9 Base\""){
                if(found!=null)throw new FormatException("ACC: несколько MOZA R9");
                found=group;
            }
            if(group!=wheel)return;
            group="wheel";
        }
        Add(group,name,t,pos-t.Length);
    }
    string found;
    public Fields(string file,string source){
        id=file; text=source;
        if(id.StartsWith("cc")){
            Parse("",Next(),0);
            if(text.Substring(pos).Trim()!="")throw new FormatException("JSON");
            if(id=="ccff"){
                if(found==null)throw new FormatException("ACC: не найдена MOZA R9 Base");
                wheel=found; pos=0; Parse("",Next(),0);
            }
        }else{
            string section="";
            string pattern=id=="etff"?@"^\s*config_lines\[[0-9]+\]:\s*""constant\s+(\w+)\s+([^""\s]+)""\s*$":
                id.StartsWith("et")?@"^\s*uset\s+(\w+)\s+""([^""]*)""\s*$":@"^\s*(\w+)\s*=\s*([^;#\s]+)\s*(?:[;#].*)?$";
            foreach(Match line in Regex.Matches(text,@"[^\r\n]+")){
                if(line.Value.TrimStart().StartsWith("[")){
                    section=Regex.Match(line.Value,@"^\s*\[([A-Za-z_0-9 ]+)\]\s*(?:[;#].*)?$").Groups[1].Value;
                    continue;
                }
                Match m=Regex.Match(line.Value,pattern);
                if(m.Success) Add(section,m.Groups[1].Value,m.Groups[2].Value,line.Index+m.Groups[2].Index);
            }
        }
        if(Values.Count==0)throw new FormatException("Нет знакомых параметров: "+id);
    }
    public string Apply(Dictionary<string,string> changes){
        var b=new StringBuilder(text);
        var keys=new List<string>(changes.Keys);
        keys.Sort((a,c)=>offsets[c].CompareTo(offsets[a]));
        foreach(string k in keys){
            string v=changes[k],old=Values[k];
            if(v==null||v.Length>40||!scalar.IsMatch(v)||Char.IsLetter(v[0])!=Char.IsLetter(old[0]))throw new FormatException(k);
            if(!Char.IsLetter(v[0])){
                double x=Double.Parse(v,CultureInfo.InvariantCulture);
                if((k.StartsWith("Force Feedback/") && (x<0||x>1)) || Math.Abs(x)>1000000 || (id.EndsWith("ff")&&(x<0||x>(id=="etff"?10: (k=="wheel/dynamicDamping"?2:1)))))throw new FormatException(k);
            }
            b.Remove(offsets[k],old.Length).Insert(offsets[k],v);
        }
        string output=b.ToString();
        var check=new Fields(id,output);
        foreach(string key in Values.Keys)if(check.Values[key]!=(changes.ContainsKey(key)?changes[key]:Values[key]))throw new FormatException(key);
        return output;
    }
}
