-------------------------------------------------------------------------------
-- Linear setpoint ramp with curved start and end segments
--
-- In smooth mode (mode = "00"), a change in new_setpt while IDLE starts
-- a ramp. The block initializes its accumulator from cur_setpt and latches
-- the segment lengths and step sizes for the duration of the ramp.
--
-- The state machine uses the 10 kHz trigger to pace three segments.
--   Start curve   Adds a step that starts at zero and grows by dy_per_pt
--                 for each of the curved_len points.
--   Linear        Adds the constant step dy for linear_len points.
--   End curve     Adds a step that falls from curved_len * dy_per_pt to
--                 dy_per_pt over the final curved_len points.
--
-- The accumulator uses 48 fractional bits. rampout is the signed 20-bit
-- output in DAC counts, and smooth_active marks the active ramp. The
-- accumulated steps determine the endpoint, so the ARM must calculate
-- the profile for the requested move.
--
-- While the ramp is active, the block uses the captured profile. When it
-- returns to IDLE, it can accept the latest changed target. On the ARM,
-- write curved_len, linear_len, dy, and dy_per_pt before writing new_setpt.
-------------------------------------------------------------------------------


library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity smooth_linear_ramp is
  port (
    clk           : in  std_logic;
    reset         : in  std_logic;
    enb           : in  std_logic;
    tenkhz_trig   : in  std_logic;
    mode          : in  std_logic_vector(1 downto 0);
    cur_setpt     : in  signed(19 downto 0);
    new_setpt     : in  signed(19 downto 0);
    linear_len    : in  std_logic_vector(31 downto 0);
    curved_len    : in  std_logic_vector(31 downto 0);
    dy            : in  signed(63 downto 0);
    dy_per_pt     : in  signed(63 downto 0);
    smooth_active : out std_logic;
    rampout       : out signed(19 downto 0)
  );
 
end entity;

architecture behv of smooth_linear_ramp is
  type state_type is (
    IDLE,
    START_CURVED, SC_CALC_DY0, SC_WAIT_DY0_MULT,
    SC_CALC_SETPT_CUR, SC_UPDATE_SETPT_LAST,
    LINEAR, LN_CALC_SETPT_CUR, LN_UPDATE_SETPT_LAST,
    END_CURVED, EC_CALC_DY0, EC_WAIT_DY0_MULT,
    EC_CALC_SETPT_CUR, EC_UPDATE_SETPT_LAST
  );
  signal state : state_type;

  signal cnt            : signed(31 downto 0);
  signal new_setpt_prev : signed(19 downto 0);
  signal curved_len_lat : signed(31 downto 0);
  signal linear_end_lat : signed(31 downto 0);
  signal total_len      : signed(31 downto 0);
  signal dy_lat         : signed(63 downto 0);
  signal dy_per_pt_lat  : signed(63 downto 0);
  signal dy0            : signed(95 downto 0);
  signal setpt_cur      : signed(95 downto 0);  -- 48 fractional bits
  signal setpt_last     : signed(95 downto 0);  -- 48 fractional bits

  signal mult_wait_cnt      : unsigned(3 downto 0);
  signal ramp_curved_active : std_logic;
  signal ramp_linear_active : std_logic;


  attribute mark_debug : string;
  attribute mark_debug of cur_setpt          : signal is "true";
  attribute mark_debug of tenkhz_trig        : signal is "true";
  attribute mark_debug of new_setpt          : signal is "true";
  attribute mark_debug of new_setpt_prev     : signal is "true";
  attribute mark_debug of linear_len         : signal is "true";
  attribute mark_debug of curved_len         : signal is "true";
  attribute mark_debug of dy                 : signal is "true";
  attribute mark_debug of dy_per_pt          : signal is "true";
  attribute mark_debug of rampout            : signal is "true";
  attribute mark_debug of setpt_cur          : signal is "true";
  attribute mark_debug of setpt_last         : signal is "true";
  attribute mark_debug of total_len          : signal is "true";
  attribute mark_debug of state              : signal is "true";
  attribute mark_debug of ramp_curved_active : signal is "true";
  attribute mark_debug of ramp_linear_active : signal is "true";
  attribute mark_debug of cnt                : signal is "true";
  attribute mark_debug of smooth_active      : signal is "true";
  
  
  
  
begin
  rampout <= resize(shift_right(setpt_last, 48), rampout'length);

  process (clk)
  begin
    if rising_edge(clk) then
      if reset = '1' or enb = '0' then
        state              <= IDLE;
        cnt                <= (others => '0');
        smooth_active      <= '0';
        new_setpt_prev     <= (others => '0');
        curved_len_lat     <= (others => '0');
        linear_end_lat     <= (others => '0');
        total_len          <= (others => '0');
        dy_lat             <= (others => '0');
        dy_per_pt_lat      <= (others => '0');
        dy0                <= (others => '0');
        setpt_cur          <= (others => '0');
        setpt_last         <= (others => '0');
        ramp_curved_active <= '0';
        ramp_linear_active <= '0';
      else
        case state is
          when IDLE =>
            ramp_curved_active <= '0';
            ramp_linear_active <= '0';
            smooth_active <= '0';

            -- Keep the previous target through the ramp so the latest
            -- request is visible when the state machine returns to IDLE.
            new_setpt_prev <= new_setpt;
            if new_setpt_prev /= new_setpt and mode = "00" then
              setpt_last <= shift_left(resize(cur_setpt, 96), 48);
              cnt <= (others => '0');
              smooth_active <= '1';

              -- Capture the entire profile on the same clock edge.
              curved_len_lat <= signed(curved_len);
              linear_end_lat <= signed(curved_len) + signed(linear_len);
              total_len <= signed(curved_len) + signed(curved_len) + signed(linear_len);
              dy_lat <= dy;
              dy_per_pt_lat <= dy_per_pt;
              state <= START_CURVED;
            end if;

          when START_CURVED =>
            if tenkhz_trig = '1' then
              ramp_curved_active <= '1';
              ramp_linear_active <= '0';
              if cnt < curved_len_lat then
                state <= SC_CALC_DY0;
              else
                state <= LINEAR;
              end if;
            end if;

          when SC_CALC_DY0 =>
            dy0 <= cnt * dy_per_pt_lat;
            mult_wait_cnt <= to_unsigned(10, mult_wait_cnt'length);
            state <= SC_WAIT_DY0_MULT;

          when SC_WAIT_DY0_MULT =>
            if mult_wait_cnt = 0 then
              state <= SC_CALC_SETPT_CUR;
            else
              mult_wait_cnt <= mult_wait_cnt - 1;
            end if;

          when SC_CALC_SETPT_CUR =>
            setpt_cur <= setpt_last + dy0;
            state <= SC_UPDATE_SETPT_LAST;

          when SC_UPDATE_SETPT_LAST =>
            setpt_last <= setpt_cur;
            cnt <= cnt + 1;
            state <= START_CURVED;

          when LINEAR =>
            ramp_linear_active <= '1';
            ramp_curved_active <= '0';
            if tenkhz_trig = '1' then
              if cnt < linear_end_lat then
                state <= LN_CALC_SETPT_CUR;
              else
                state <= END_CURVED;
              end if;
            end if;

          when LN_CALC_SETPT_CUR =>
            setpt_cur <= setpt_last + dy_lat;
            state <= LN_UPDATE_SETPT_LAST;

          when LN_UPDATE_SETPT_LAST =>
            setpt_last <= setpt_cur;
            cnt <= cnt + 1;
            state <= LINEAR;

          when END_CURVED =>
            ramp_linear_active <= '0';
            ramp_curved_active <= '1';
            if tenkhz_trig = '1' then
              if cnt < total_len then
                state <= EC_CALC_DY0;
              else
                smooth_active <= '0';
                state <= IDLE;
              end if;
            end if;

          when EC_CALC_DY0 =>
            dy0 <= (total_len - cnt) * dy_per_pt_lat;
            mult_wait_cnt <= to_unsigned(10, mult_wait_cnt'length);
            state <= EC_WAIT_DY0_MULT;

          when EC_WAIT_DY0_MULT =>
            if mult_wait_cnt = 0 then
              state <= EC_CALC_SETPT_CUR;
            else
              mult_wait_cnt <= mult_wait_cnt - 1;
            end if;

          when EC_CALC_SETPT_CUR =>
            setpt_cur <= setpt_last + dy0;
            state <= EC_UPDATE_SETPT_LAST;

          when EC_UPDATE_SETPT_LAST =>
            setpt_last <= setpt_cur;
            cnt <= cnt + 1;
            state <= END_CURVED;
        end case;
      end if;
    end if;
  end process;
end architecture;     
          
          
          
  


 
